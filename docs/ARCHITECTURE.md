# Rewards Filter — Architecture Specification

**v1 Target Specification · 2026-12-17** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a **single-Mac, local-only** personal application for **macOS 26+**. There is no iOS companion app, no CloudKit or WebDAV sync, no App Group, and no built-in backup or full-library restore. This specification defines the finalized v1 Swift 6 target architecture across module boundaries, the 9-table local SQLite schema (`v1_mac_local`), domain invariants, Mac acquisition and local AI execution, offline in-app search and deduplication recall, scheduled Mac notifications, and focused v1 native macOS UI binding.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) defines the local oMLX hybrid (`d3-flash-oQ4e` Decision API + `Qwen3.5-4B-8bit`) inference contracts, schemas, dual-guarded link-safety gating, optional one-time backfill API override, batch reanalysis, and empirical evaluation benchmarks.

> **Implementation status (2026-12-17):** The three SwiftPM libraries (`DealRadarCore`, `DealRadarAI`, `DealRadarMacEngine`) implement the single-Mac local-only kernel (`v1_mac_local`, 9 SQLite tables), atomic `VoucherGroup` replication across surviving members, `LocalMerge` array deduplication, receipt confirmation, verified airline validity projections, and single-snapshot `NotificationReconciler`. The native SwiftUI preview targets use synthetic data; they are not production apps. Real data ingestion, verified upstream airline fields, and live notification delivery are separate acceptance gates. Remaining v1 kernel and app targets include `offers.change_history_json` (in-place material change history), permanent series-level ignore, F5 standalone JSON/Markdown export, `purgeOffer(id:)` / batch restore / empty-trash helpers, `PendingActionPlanner`'s 4th non-counted `Active Progress` projection, multi-entity `LocalSearchEngine` indexing, local `sources` error-case tagging and `.jsonl` export for the Consumed Message Log, the production macOS app target (`DealRadar` + `MenuBarExtra`), and retirement of legacy `ios/DealRadarIOS.xcodeproj`.

---

## 1. System Overview & Architectural Boundaries

Rewards Filter runs entirely on one Mac, separating **acquisition and local AI reasoning** (`DealRadarMacEngine` + `DealRadarAI`) from a **local-only domain kernel** (`DealRadarCore`) that powers the native macOS workspace.

```text
                    Mac (DealRadar + DealRadarMacEngine)
  ┌─────────────────────────────────────────────────────────────────────┐
  │ Messages (chat.db) ───┐                                             │
  │ wx-db (future port)───┼─► SourceAdapter ─► sources (dual-lane queue)│
  │ LinkMeta / Import ────┘         │                                   │
  │                                 ▼                                   │
  │     DealRadarAI (local oMLX hybrid: d3-flash-oQ4e Decision API +    │
  │     Qwen3.5-4B-8bit; optional fast remote API for one-time backfill)│
  │     JointGate · Discover · FactRead · LinkSafety · Match · Fit      │
  │     Planning (on reminder opt-in) · Summarize (on-demand)           │
  │                                 │                                   │
  │                                 ▼                                   │
  │  AirlineMileage ───► EvidenceGuard ──► Domain Repositories (WAL)    │
  │  (API only, Keychain)                       │                       │
  └─────────────────────────────────────────────┼───────────────────────┘
                                                ▼
                     ┌──────────────────────────────────────┐
                     │    DealRadarCore (macOS 26+ local)   │
                     │    SQLite (v1_mac_local · 9 tables)  │
                     │    Repositories · LocalMerge · Fit   │
                     │    LocalSearch · PendingActionPlanner│
                     │    CalendarPlanner · Reconciler      │
                     └──────────────────┬───────────────────┘
                                        │
                                        ▼
                      DealRadar (macOS App + MenuBarExtra)
                 Discovery · Tracking · Wallet · LocalSearch
                 Pending Actions · Operations · Local Reminders
```

### Core Architectural Choices

| Dimension | Finalized v1 Target Specification |
|---|---|
| **Platform & topology** | **Single-Mac local-only** (`Package.swift`: `.macOS(.v26)`). Mac owns source acquisition, local AI inference, flat offer evidence consolidation, airline API balance refresh, on-demand schedule planning, single-item & date-range batch reanalysis, operations status/logs, offline search, and local scheduled reminders. No iOS companion app, no CloudKit, and no WebDAV. |
| **AI runtime** | Ongoing live inference runs on two co-resident local oMLX (`127.0.0.1`) models (each strictly under 10 GB, ~10.61 GB combined): **`d3-flash-oQ4e`** (~5.31 GB, Apache-2.0, `POST /v1/decisions`) for `JointGate`, calibrated `Match` (`p >= 0.50`), and `LinkSafety`; **`Qwen3.5-4B-8bit`** (~4.93 GB, concurrency = 2) for `Discover`, 18-field `FactRead`, `Extract(Fit)`, `VisionPosterAnalyzer`, `Planning`, and `Summarize`. For the **one-time initial full history scan** only, the user may optionally configure a fast remote OpenAI-compatible HTTP endpoint (`decisionModel = nil`, Keychain `apiKey`, concurrency 4–16), which transparently falls back to Chat codecs while preserving the exact same schemas and `EvidenceGuard` rules before returning to local oMLX. |
| **Auto-tracking & enrichment boundaries** | **Campaign progress:** recorded automatically only from personal official notices explicitly naming a campaign (`FactRead.campaignName != nil`) with unambiguous offer and period/occurrence; intermediate spend is an optional manual memo. **Airline miles:** refreshed exclusively via Mac official airline API replay (with session-reauth state strictly separated from balance checkpoints). **Entitlement usage & balance:** explicit official debit and remaining-count SMS update embedded `logs_json` only on a unique pool match, with deterministic Swift sign enforcement. **External links (A9.2):** OpenGraph card preview auto-fetched at ingestion only after passing **both** a deterministic Swift personal-token/SSRF URL guard and a local AI one-time-link safety gate (`LinkSafetyCodec`), falling back to the raw link otherwise. **Posters:** Apple Vision decodes square `QR#` codes and full-resolution originals are preserved locally in `AttachmentStore`. **Reanalysis (D3):** single-item and date-range batch reanalysis preview diffs before applying and respect user locks, splits, and `originKey` idempotency. |
| **Discovery relevance & search** | **Automatic relevance only** (no manual interest-rule configuration, no `Following` / `All` / `Not Followed` peer scopes). Discovery exposes two peer scopes—**Discovery (`发现`)** and **Favorites (`收藏`)**—plus persistent per-offer dismissal (`不感兴趣`, single-offer only, reversible via secondary entry) and permanent series-level ignore as a distinct scope. Favorites hides expired offers and retains favorited ineligible offers; manually created `+` offers bypass `isAssociated` filtering and appear directly in default Discovery. **9 local Mac SQLite tables**. In-app search runs offline in memory via `LocalSearchEngine` (`NLTokenizer`, Pinyin, aliases, synonyms across Offers, Tracking, Wallet entitlements, and Holdings/Cards) paired with toolbar inline SwiftUI `.searchable(tokens:)` and **4 core temporary Discovery filter dimensions** (`institution`, `category`, `favorite`, `eligibility` + temporary `查看不适用` toggle; no saved/named queries; `CoreSpotlight` & AI Q&A defer to v1.1). Internal dedup/attribution recall is decoupled via `entity_keys` intersection and 5-signal ranking. |
| **Write & concurrency model** | Focused domain repositories (`OfferRepository`, `WalletRepository`, `SourceRepository`, `ReceiptConfirmationService`) sharing GRDB SQLite WAL write serialization, guarded by deterministic `EvidenceGuard`, uniform `scale = 2` `ScaledQuantity`, deterministic `participations.id` and `originKey` idempotency, flat offer evidence absorption (preserving personal fields & official precedence, no parent-pointer chains), `LocalMerge` idempotent array deduplication, local optimistic concurrency (`WriteConflict`), and explicit per-table local edit locks (`offers.tracking_state` + slimmed `offers.user_field_ts_json`, `participations.tracking_source` + `tracking_generation` + `enrollment_locked`, and `entitlements.locked_fields_json` + `unlinked_holding_ids_json`). |
| **Pending summary & notifications** | **Pending Actions summary** (7-day window + receipt confirmations, 4 sections: 3 counted action groups plus non-counted `Active Progress`) is derived directly from local business records via `PendingActionPlanner.plan(...)`, independent of reminder toggles, mute, or OS permissions. Tracked `待定` (`fit == .pending`) occurrences may opt into official reminders and count in Section 3 (`trackedDeadlinesAndDrops`) / `badgeCount` with an explicit verification prompt. **Notifications are scheduled-only** via `CalendarPlanner.planReminders(...)` and single-snapshot `NotificationReconciler.reconcile(...)` (no instant achievement/claim/payout alerts): 3 normal triggers (wallet expiry & verified airline validity at 7d/1d, opt-in tracked deadline/signup at fixed 1d/1h leads, opt-in timed drop at 10m) plus bounded overdue payout checks (D+1, D+8 only when an official latest payout deadline exists) and independent additive local personal reminder times (`personal_reminders_json`, preserved when `reminder_level` turns `.off`, deduplicated within 10m), **Off / On** reminder levels (`must_grab` only for timed drops, `.timeSensitive` and exempt from quiet hours), date-only daytime reminders, and quiet-hour deferral/pre-alerts for ordinary timed drops. |
| **Backup policy** | **No built-in backup or full-library restore workflow in v1.** Single-user archival is handled outside the app (e.g., Time Machine). Permanent Mac business originals, short-lived Toast undo, and 30-day trash remain independent. |
| **App Groups** | **None.** No new Apple App Group is provisioned, and no existing App Group is assumed. Features requiring a shared extension/widget container (such as a Share Extension) are excluded. All workflows run directly inside the main macOS app bundle (`dev.moooyo.rewardsfilter`). |

---

## 2. Package & Target Graph

The SwiftPM workspace provides **3 library targets** and **2 unit test targets** (`Package.swift`, `.macOS(.v26)`). The native macOS SwiftUI app target (`DealRadar` + `MenuBarExtra`) is planned for **Step 4** as an Xcode target with automatic signing; offline AI evaluation runs via `scripts/eval_ai_pipeline_4b.py` (no Swift CLI target exists in `Package.swift`).

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS 26+ local kernel — depends ONLY on GRDB + Apple system frameworks]
│   ├── Resources/
│   │   └── IssuerLogos/               # Bundled verified issuer artwork assets
│   ├── Domain/
│   │   ├── ValueTypes.swift           # Uniform scale=2 ScaledQuantity, CivilDate, DropSchedule, AttachmentRef, enums
│   │   ├── OfferModels.swift          # OfferRecord, OfferEntry, FitPredicate, OfferPlanningRules, OfferEvidence (+ target OfferFieldChange)
│   │   ├── ParticipationModels.swift  # HoldingRecord, ParticipationRecord, ProgressSnapshot, UserProfileRecord
│   │   ├── EntitlementModels.swift    # EntitlementRecord, EntitlementBucket, AirlineMetadata, RewardMetadata (VoucherGroup), EntitlementLogEntry
│   │   ├── SourceModels.swift         # SourceRecord, SourceBlock (B1/B2), VisionCodeRegion (QR1/QR2), PendingFactItem
│   │   ├── EventIdentity.swift        # OccurrenceIdentity, OccurrenceState, PersonalReminderTime, AirlineEventIdentity, ActionEventIdentity
│   │   └── AIContracts.swift          # DiscoverCard, MatchChoice, FactReadItem(18 fields), PosterCodeAttribution, LinkSafetyDecision
│   ├── Rules/
│   │   ├── IssuerRegistry.swift       # Canonical bank/payment/merchant alias normalization & entity_keys extraction
│   │   ├── EvidenceGuard.swift        # Deterministic validation gate (campaignName != nil, unique pool/period, category sign, no airline SMS, originKey)
│   │   ├── EntryNormalizer.swift      # URL normalization, text+QR deduplication & primary-entry ordering
│   │   ├── FitEvaluator.swift         # Kleene 3-valued flat-DNF eligibility engine (Target: structured FitEvaluation with matched cards & reasons)
│   │   ├── OfferVisibility.swift      # Current providers, scoped search and reversible dismissal
│   │   ├── BalanceCalculator.swift    # Progress snapshot headline selector & signed-sum shared pool balances
│   │   ├── PendingActionPlanner.swift # Seven-day action summary and badge, independent of OS notification state
│   │   └── CalendarPlanner*.swift     # Calendar, occurrences, airline validity and scheduled Mac reminders sharing typed event identities
│   ├── Search/
│   │   └── LocalSearchEngine.swift    # Offline in-memory NLTokenizer + CFStringTransform Pinyin + alias + domain synonym scorer (temporary filters only)
│   ├── Storage/
│   │   ├── DatabaseContainer.swift    # Private Mac-local GRDB DatabasePool (WAL, v1_mac_local 9-table schema)
│   │   ├── FieldEdits.swift           # WriteConflict, FieldClock & LocalMerge (idempotent array dedup & participation consolidation)
│   │   ├── OfferRepository.swift      # Offers CRUD, flat merge, evidence split, per-offer dismissal, 30-day trash & Toast undo
│   │   ├── WalletRepository.swift     # Holdings, participations (deterministic ID), progress snapshots, entitlements, atomic VoucherGroup & airline refresh
│   │   ├── SourceRepository*.swift    # Mac sources dual-lane queue, stream cursors, delayed attachment retry, atomic fact commit & enrollment review
│   │   ├── ReceiptFact.swift          # Mac-local receipt ownership, review decisions and applied effect references
│   │   ├── ReceiptObservation.swift   # Receipt identity normalization and observation matching
│   │   ├── ReceiptConfirmationService.swift # Campaign, pool & voucher receipt review confirmation and undo
│   │   └── AttachmentStore.swift      # Content-addressed attachments/<sha256>.<ext> (atomic fsync + rename)
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Atomic single-snapshot UNUserNotificationCenter diff (quiet hours, must_grab, tap-to-open routing)
│   ├── UI/
│   │   └── QRCodeRenderer.swift       # Native QR code rendering for voucher/entry inspection
│   └── Stores/
│       └── WorkspaceStores.swift      # [Planned Step 4 — not yet in repo] @MainActor @Observable stores driven by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends on DealRadarCore domain contracts, zero DB handles]
│   ├── OMLXClient.swift               # Local oMLX hybrid client (/v1/chat/completions + /v1/decisions) & remote Chat backfill override, /v1/models check, <think> strip
│   ├── JointGateCodec.swift           # Decision API joint pre-gate (hasOffer + hasFact) on d3-flash-oQ4e
│   ├── VisionPosterAnalyzer.swift     # Apple Vision square QR decoding (QR# via VNDetectBarcodesRequest)
│   ├── DiscoverCodec.swift            # Pure single-task Pass 1 UI-first 8-field Discover
│   ├── MatchCodec.swift               # Calibrated Decision choice (p >= 0.50 on d3-flash-oQ4e) with strict Chat {"match":"A"|...|"NONE"} fallback
│   ├── FactAndExtractCodec.swift      # Chat FactGate fallback + 18-field FactRead(b512) + Fit(DNF) / Planning
│   ├── LinkSafetyCodec.swift          # Local AI one-time / personal-link gate (Decision API predicate with Chat fallback) before OpenGraph fetch
│   └── SummarizeCodec.swift           # On-demand read-only Markdown summary of an offer's raw evidence
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift        # Dual-cursor incremental + backfill paging contract with selectionGeneration guard
│   │   ├── MessagesAdapter.swift      # Read-only inbound chat.db reader (guid dedup, live/backfill cursors, attributedBody decode, delayed .icloud retry)
│   │   ├── WxDBAdapter.swift          # Placeholder port reserved for future wx-db pull integration (no direct WeChat access)
│   │   ├── LinkMetadataAdapter.swift  # Dual-guarded OG preview: Swift token/SSRF guard + LinkSafetyCodec -> LPMetadataProvider / 64 KB HTTPS GET
│   │   └── AirlineMileage/            # Mac-only airline balance refresh (WKWebView login + URLSession JSON replay, Mac Keychain creds)
│   └── Processing/
│       ├── HardCandidateFilter.swift  # Decoupled dedup/attribution recall: entity_keys intersection + <=8 full pass + 5-signal Top-8
│       ├── PipelineOrchestrator.swift # Coordinates Discover -> FactGate/FactRead ordering, Match, Fit, Visual, LinkMeta -> EvidenceGuard & batch reanalysis
│       └── InferenceQueue.swift       # Actor queue: live priority ahead of backfill; concurrency 2 (local oMLX) or 4-16 (one-time fast API)
│
├── DealRadar       [Planned Step 4 macOS App + MenuBarExtra (Xcode target)] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
└── scripts/eval_ai_pipeline_4b.py + EvalFixtures/ai_pipeline/               # Offline Python 4B evaluation harness (non-production)
```

---

## 3. Data Model & Storage

The Mac maintains one private GRDB `DatabasePool` at `~/Library/Application Support/RewardsFilter/library.sqlite` with `PRAGMA journal_mode = WAL`, `synchronous = NORMAL`, and `busy_timeout = 5000`. Repositories enforce referential invariants and cascade cleanup, and UI queries join safely.

The clean-slate schema (`v1_mac_local`) defines **9 local Mac SQLite tables**: `sources`, `receipt_facts`, `offers`, `discovery_results`, `holdings`, `participations`, `entitlements`, `user_profile`, and `local_kv`. Progress snapshots and entitlement ledgers remain embedded on their parent records.

All multi-writer and cloud synchronization metadata has been removed from the schema and models: there are no `ck_system_fields`, `sync_dirty`, `local_revision`, `ai_updated_at`, `system_updated_at`, `holdings.user_field_ts_json`, `user_profile.user_field_ts_json`, `participations.user_field_ts_json`, `entitlements.user_field_ts_json`, `user_profile.primary_reminder_device`, `unlock:<field>` tombstones, `enrollment_source:<id>` clocks, 4-clock campaign tracking maps, `pending_ck_deletes`, `pending_asset_uploads`, or `ck_sync_engine_state`.

Local edit protection and tracking state are explicit per table:
- **`offers` (`tracking_state` + slimmed `user_field_ts_json`):** explicit `tracking_state` enum (`untracked | auto_tracked | explicit_tracked | explicit_stopped`) alongside `tracked_at`; `user_field_ts_json` holds strictly per-field AI-overwrite locks (the 10 AI-editable fields, unlocked by deleting the key) and explicit merge-conflict markers for `is_favorite`/`is_dismissed`.
- **`participations` (`tracking_source` + `tracking_generation` + `enrollment_locked`):** `user_field_ts_json` is removed completely and replaced by explicit `tracking_source` (`none | auto | explicit | stopped`), monotonic `tracking_generation` (invalidating stale drafts across stop/rejoin), and `enrollment_locked` (`0 | 1`).
- **`entitlements` (`locked_fields_json` + `unlinked_holding_ids_json`):** `user_field_ts_json` is removed completely and replaced by two typed non-timestamp sets: `locked_fields_json` (AI-lock protection on `credential_code`, `expires_at`, `expected_payout_deadline`, `value_display`, `state`) and `unlinked_holding_ids_json` (explicit holding-unlink history distinguishing formerly limited allowance pools from client-wide pools and blocking unwanted auto-relinking).

The `discovery_results` table addresses a reproduced replay failure: after a merge, split, or purge, a delayed poster must follow the individual discovery result, not its original draft ID or a second model guess. A source can have several independent outputs. A result stores its current owner, not a chain of aliases. Retiring an output sets `offer_id = NULL` and keeps only the local result key and source association until the source is removed.

The `receipt_facts` table is the local source of truth for receipt decisions, not a second balance ledger or a general action log. Each row keeps the original source, anchor and optional verified action offset, current decision and version, reviewed evidence, owner scope, and concrete effect references. A captured source does not persist pending, dismissed, or applied arrays. The pending list is a read-only query projection, never a way to seed decisions at capture time. Filter pending candidates by offer in SQL before decoding review payloads. Source, offer, participation, log, and entitlement lookups support correction in both directions. If the last association candidate disappears, end the local review without deleting a separately owned voucher. Purge retains a minimal replay guard without deleting independent grants.

Receipt identity is independent of campaign assignment and posting. A confirmed item points at the actual stored participation, progress or pool log, and/or granted entitlement IDs. A pending association may already point at an independently valid coded voucher. Selecting the period binds that asset instead of granting it again. A review undo checks the database session and the decision version; a material change also invalidates an outstanding enrollment or dismissal undo. An attachment-only retry does not invalidate the original text evidence.

Progress supplementation and local consolidation preserve known amounts and cutoff dates for the same official posting while retaining tombstones. All receipt periods pass the same validity check whether proposed or entered manually. A correction to automatic attribution must not issue a second enrollment or reverse an explicit user choice. The Mac action badge is the kernel count; non-actionable progress reviews remain browsable without contributing to that count.

### Voucher Group Storage (Single-Mac Atomic `VoucherGroup`)

Use one matching policy for the first read and supplementation. Index exact identities and codes within a batch, then compare verified action scope. One verb may cover two periods; one use may be described twice next to a balance. Treat interchangeable units as a count only while assignments have identical consequences. Only validated personal deliveries can propose codes. Collect candidates before writing. Directly issued codes bypass group lookup.

For multi-voucher issuances whose codes arrive separately from their count, `RewardMetadata.VoucherGroup` (`revision`, `members`, `codes`, `expiriesByCode`, `assignments`, `retiredCodes`, `hadUnassignedDeletion`) is stored in `metadata_json` and **replicated atomically across all surviving active members in one SQLite transaction** on every group mutation:
- **`supplementVoucherGroup`:** merges newly observed candidate codes and code-keyed expiry dates across all surviving active members without resurrecting codes in `retiredCodes`.
- **`pairVoucherCode`:** validates the live revision, members, and remaining candidates (`WriteConflict.stale("credential")` on mismatch), assigns the selected code to the chosen member, increments `revision`, and replicates the updated `VoucherGroup` across all members. Automatic deduction of a final 1-unit + 1-code pair runs during explicit pairing **only** when `hadUnassignedDeletion != true`.
- **Read projection (`projectVoucherGroups`):** only a complete active member set projects a read-only `VoucherView` (`credentialCode`, code-specific `expiresAt` when a single unambiguous date exists and neither a unit expiry nor a personal edit/clear overrides it, and unresolved `VoucherPairing`). Wallet queries, notification snapshots, and command results share the same projection without mutating persisted `storedCode`/`storedExpiry`, usage logs, or wallet counts.
- **Strict 1A deletion & Q3 purge:**
  - `softDeleteEntitlement` and `purgeEntitlement` atomically shrink the `VoucherGroup` across all surviving active siblings in the same SQLite transaction.
  - Removing an **assigned** member removes its mapping and adds its known code to `retiredCodes`, blocking replay or duplicate-SMS resurrection (`retiredVoucherGroupHost`) while any survivor exists.
  - Removing an **unassigned** member sets `hadUnassignedDeletion = true` and retains all unassigned candidate codes on the surviving group **without auto-pairing**, even when only 1 unit and 1 code remain.
  - `restoreEntitlement` rejoins any live active group sharing the same `issuance_batch_id` (unretiring and rebinding the restored member's prior assigned code if still retired and unused) and replicates the updated snapshot to all active siblings, or restores as a solo group if no active sibling remains.
  - Purging the **last** member retires its receipt references and deletes the row, removing the group relation completely (**Q3**).

A receipt matching multiple existing vouchers and a late code conflicting with another voucher use the same voucher review command. The latter can retain an independent unit or fold an untouched provisional unit into the selected voucher. Revalidate live scope, usage, and edits at confirmation. Never remove a used unit to resolve a duplicate.

The local review payload identifies which scope dimensions were chosen; candidate lists do not establish authority. Recompute eligibility from current records. Persist genuine decisions and their causal context, not a second history or an independent schedule state machine.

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
    public let weekdays: [Int]?     // 1=Mon...7=Sun when cadence == .weekly (nil must NOT expand daily)
    public let dayOfMonth: Int?     // 1...31 when cadence == .monthly (nil must NOT fabricate day 1)
    public let oneTimeDate: CivilDate? // when cadence == .oneTime
}

public struct AttachmentRef: Codable, Hashable, Sendable {
    public let sha256: String       // Content-addressed key matching AttachmentStore
    public let ext: String          // Normalized file extension, e.g. "png", "jpg", "pdf"
    public let role: AttachmentRole // .poster | .manualPhoto | .credential | .document
    public let sourceId: String?    // Optional originating Mac sources.id (supports multi-source attribution for splits)
    public let caption: String?
}

/// v1 reminder level (C3/C4):
///   - Ordinary tracked activities: `.off` | `.normal`
///   - Timed drops only: `.off` | `.normal` | `.mustGrab` (.timeSensitive, exempt from quiet hours)
public enum ReminderLevel: String, Codable, Hashable, CaseIterable, Sendable {
    case off
    case normal                     // On for ordinary reminders
    case mustGrab = "must_grab"     // Valid for timed drops only
}
```

### 3.2 SQLite Schema (9 Local Mac Tables — `v1_mac_local`)

The SQL below matches the clean-slate `v1_mac_local` migration in [DatabaseContainer.swift](../Sources/DealRadarCore/Storage/DatabaseContainer.swift). Pending target additions are commented out.

```sql
-- 1. Authorized inputs, host-assigned B#/QR# anchors, revisioning, bounded attachment retries & dual-lane status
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
    -- Target (Consumed Message Log, local-only — never uploaded):
    -- error_flag             INTEGER NOT NULL DEFAULT 0, -- 1 => flagged misprocessed message
    -- error_category         TEXT,                       -- false_negative | false_positive | extraction_error | merge_or_routing_error | receipt_or_progress_error | other
    -- error_note             TEXT,                       -- optional expected-outcome note
    -- flagged_at             TEXT,                       -- ISO-8601 UTC instant when flagged
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending
    ON sources(received_at DESC)
    WHERE discover_status = 'pending' OR fact_status = 'pending';

-- 2. Current receipt review decisions and applied effect references, committed in the same transaction as their effects
CREATE TABLE receipt_facts (
    id               TEXT PRIMARY KEY NOT NULL,
    source_id        TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    source_revision  INTEGER NOT NULL,
    anchor           TEXT NOT NULL,
    category         TEXT NOT NULL,
    evidence_offset  INTEGER,
    decision         TEXT NOT NULL CHECK(decision IN ('pending','applied','dismissed','retired')),
    version          INTEGER NOT NULL,
    review_json      TEXT NOT NULL,
    offer_id         TEXT,
    period_key       TEXT,
    holding_id       TEXT,
    slot             TEXT,
    participation_id TEXT,
    log_id           TEXT,
    entitlement_ids  TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX idx_facts_source ON receipt_facts(source_id, anchor, category);
CREATE INDEX idx_facts_pending ON receipt_facts(source_id) WHERE decision = 'pending';
CREATE INDEX idx_facts_offer ON receipt_facts(offer_id, period_key);
CREATE INDEX idx_facts_part ON receipt_facts(participation_id);
CREATE INDEX idx_facts_log ON receipt_facts(log_id);

-- 3. Discoverable offers (flat evidence absorption, split AI fit vs. user planning, local attachments, AI-lock timestamps)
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
    fit_json                   TEXT,          -- nullable FitPredicate (AI-owned unless field-locked)
    fit_override               TEXT,          -- NULL => dynamic FitEvaluator(fit_json, holdings); else 'eligible' | 'ineligible'
    planning_json              TEXT,          -- nullable OfferPlanningRules (pre-filled on reminder opt-in -> locked via user_field_ts_json)
    -- Enrichment, local attachments, chronological evidence timeline & user notes
    entries_json               TEXT NOT NULL DEFAULT '[]', -- [OfferEntry], deduplicated with primary action first
    attachments_json           TEXT NOT NULL DEFAULT '[]', -- [AttachmentRef]: local poster/photo/document refs
    evidence_json              TEXT NOT NULL DEFAULT '[]', -- [OfferEvidence]: bounded raw official excerpts & community reports (<= 2 KB/note)
    user_notes                 TEXT,                       -- user's own freeform notes (never touched by AI)
    ai_summary_markdown        TEXT,                       -- optional read-only summary generated on explicit user tap
    -- Split constraints, per-offer dismissal & lifecycle
    split_from_ids_json        TEXT NOT NULL DEFAULT '[]', -- Offer IDs explicitly split from this offer
    split_from_source_ids_json TEXT NOT NULL DEFAULT '[]', -- Source IDs explicitly split out (never re-merged)
    source_ids_json            TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list
    is_dismissed               INTEGER NOT NULL DEFAULT 0, -- suppress only this offer, preserve favorite
    is_favorite                INTEGER NOT NULL DEFAULT 0, -- Preserved even while dismissed; restored dismissal returns to Favorites
    tracked_at                 TEXT,                       -- First-added-to-Tracking UTC instant for stable newest-first Tracking sort (G7)
    tracking_state             TEXT NOT NULL DEFAULT 'untracked', -- untracked | auto_tracked | explicit_tracked | explicit_stopped
    published_at               TEXT NOT NULL, -- Pinned to original publication time (never bumped by material updates, reposts, or reanalysis)
    deleted_at                 TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    created_at                 TEXT NOT NULL,
    user_field_ts_json         TEXT NOT NULL DEFAULT '{}'  -- Per-field AI-overwrite locks (10 AI-editable fields) & explicit favorite/dismissed merge markers
    -- Target (v1 retained scope, M8):
    -- change_history_json     TEXT NOT NULL DEFAULT '[]'  -- [OfferFieldChange]: in-place material-change date & before/after values (G4)
    -- series_key / series-level ignore state              -- permanent series-level ignore, distinct from per-offer dismissal & stop tracking
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_issuer);

-- 4. Ownership of individual discovery outputs; a null owner retires this exact result for the lifetime of its source
CREATE TABLE discovery_results (
    result_id TEXT PRIMARY KEY NOT NULL,
    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    offer_id  TEXT REFERENCES offers(id) ON DELETE SET NULL
);
CREATE INDEX idx_discovery_owner ON discovery_results(offer_id, source_id);

-- 5. Personal catalog (cards, accounts, memberships & regions — managed inside unified Wallet)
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
    created_at            TEXT NOT NULL,
    updated_at            TEXT NOT NULL
);

-- 6. Scoped participation per (offer, period, optional holding) with deterministic UUIDv5 scope ID & embedded progress snapshots
CREATE TABLE participations (
    id                      TEXT PRIMARY KEY, -- Deterministic UUIDv5 from (offer_id, period_key, COALESCE(subject_holding_id, ''))
    offer_id                TEXT NOT NULL,    -- logical ref to offers.id
    period_key              TEXT NOT NULL,    -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id      TEXT,             -- optional logical ref to holdings.id
    enrollment_state        TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped
    enrollment_locked       INTEGER NOT NULL DEFAULT 0,           -- 1 => user confirmed/locked enrollment against automatic override
    tracking_enabled        INTEGER NOT NULL DEFAULT 0,           -- one-tap Track sets 1 immediately (reminders stay off)
    tracking_source         TEXT NOT NULL DEFAULT 'none',         -- none | auto | explicit | stopped
    tracking_generation     INTEGER NOT NULL DEFAULT 0,           -- Monotonic counter invalidating stale drafts across stop/rejoin
    reminder_level          TEXT NOT NULL DEFAULT 'off',          -- off | normal | must_grab (drops only)
    occurrence_states_json  TEXT NOT NULL DEFAULT '{}',           -- [occurrenceKey: OccurrenceState] independent confirm/skip per occurrence in period
    personal_reminders_json TEXT NOT NULL DEFAULT '[]',           -- [PersonalReminderTime] optional local personal reminder instants (C3)
    quota_use_ids_json      TEXT NOT NULL DEFAULT '[]',           -- Unique actions; YYYY-MM-DD::action for date-scoped quota use
    logs_json               TEXT NOT NULL DEFAULT '[]',           -- [ProgressSnapshot], soft-deletable by deletedAt
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    created_at              TEXT NOT NULL
);
CREATE UNIQUE INDEX idx_participations_scope
    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

-- 7. Unified Wallet (6 independent families) with deterministic AI UUIDv5 ID, local attachments & embedded ledger
CREATE TABLE entitlements (
    id                       TEXT PRIMARY KEY, -- Deterministic UUIDv5 from origin_key for AI grants; random UUID for manual items
    origin_key               TEXT UNIQUE,      -- deterministic AI idempotency key (null for manual creations)
    family                   TEXT NOT NULL,    -- voucher_instance | allowance_pool | points_miles_account | membership_status | standing_privilege | recurring_claim_right
    issuer                   TEXT NOT NULL,
    canonical_issuer         TEXT NOT NULL,    -- Normalized via IssuerRegistry for wallet grouping & search
    title                    TEXT NOT NULL,
    value_display            TEXT NOT NULL,
    credential_code          TEXT,
    entry_url                TEXT,
    attachments_json         TEXT NOT NULL DEFAULT '[]', -- [AttachmentRef]: local voucher images / manual photos
    linked_holding_ids_json  TEXT NOT NULL DEFAULT '[]', -- shared pool referenced once by multiple cards
    linked_offer_id          TEXT,          -- optional logical ref to offers.id (UI tolerates deleted parent offers)
    linked_participation_id  TEXT,          -- optional logical ref to participations.id (ties delayed award to earned period)
    period_key               TEXT,          -- e.g. "2026-12" earned period even when delivered in Jan
    issuance_batch_id        TEXT,          -- groups multi-voucher grants from one official notice (R1)
    expires_at               TEXT,          -- nullable civil date or ISO-8601 instant
    expected_payout_deadline TEXT,          -- Official latest payout date for state='promised' (bounded D+1/D+8 checks; estimates excluded)
    buckets_json             TEXT NOT NULL DEFAULT '[]', -- [EntitlementBucket]: official airline expiry & qualification batches from API
    metadata_json            TEXT NOT NULL DEFAULT '{}', -- AirlineMetadata or RewardMetadata (VoucherGroup, fulfillment refs, allowanceEligibility)
    logs_json                TEXT NOT NULL DEFAULT '[]', -- [EntitlementLogEntry], soft-deletable by deletedAt
    state                    TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired | credited | fulfilled
    muted                    INTEGER NOT NULL DEFAULT 0,        -- independent alert mute (Q1; does NOT hide from 7-day Pending Actions)
    source_ids_json          TEXT NOT NULL DEFAULT '[]',
    deleted_at                TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    created_at                TEXT NOT NULL,
    locked_fields_json        TEXT NOT NULL DEFAULT '[]', -- Locked AI-editable field names (e.g. credential_code, expires_at, state)
    unlinked_holding_ids_json TEXT NOT NULL DEFAULT '[]'  -- Explicitly unlinked/deleted holding IDs (formerly-limited pool & relink guard)
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

-- 8. Personal profile, quiet hours & reminder preferences (single row id = 'default')
CREATE TABLE user_profile (
    id                    TEXT PRIMARY KEY, -- 'default'
    catalog_initialized   INTEGER NOT NULL DEFAULT 0,  -- 0 => missing bank is 待定; 1 => missing bank is 不适用
    quiet_start_hour      INTEGER NOT NULL DEFAULT 23, -- 0...23 local reminder quiet-hours start
    quiet_end_hour        INTEGER NOT NULL DEFAULT 8,  -- 0...23 local reminder quiet-hours end
    daytime_reminder_hour INTEGER NOT NULL DEFAULT 10, -- Designated daytime reminder hour for date-only deadlines (C3/C5)
    updated_at            TEXT NOT NULL
);

-- 9. Atomic local control state (stream cursors & source selectionGeneration)
CREATE TABLE local_kv (
    key        TEXT PRIMARY KEY,
    value_blob BLOB NOT NULL,
    updated_at TEXT NOT NULL
);
```

#### Schema Alignment Summary

| Table | Implemented / Pending State | Purpose |
|---|---|---|
| `sources` | Implemented dual-lane queue & revisioning; pending local-only `error_flag`, `error_category`, `error_note`, `flagged_at` | Authorized message capture and Mac Operations Center Consumed Message Log (SMS vs. WeChat separated) with local error-case tagging and `.jsonl` export for offline prompt tuning. |
| `offers` | Implemented `tracked_at`, `tracking_state`, `is_dismissed`, `provider_keys_json`, slimmed `user_field_ts_json`; pending `change_history_json` and permanent series-level ignore | Stable newest-first Tracking sort (G7); explicit campaign tracking state (`untracked | auto_tracked | explicit_tracked | explicit_stopped`); slimmed `user_field_ts_json` strictly for AI-overwrite locks and explicit favorite/dismissed merge markers; in-place material-change annotations (G4) and series-level ignore. |
| `holdings` | Clean local schema (no sync columns or `user_field_ts_json`) | Field-by-field optimistic draft comparison (`FieldClock` / `WriteConflict`) guards local edits without multi-writer sync metadata. |
| `participations` | Implemented `occurrence_states_json`, `personal_reminders_json`, `tracking_source`, `tracking_generation`, `enrollment_locked`; narrowed `reminder_level` | Independent per-occurrence confirm/skip within a period; independent additive local personal reminder instants (C3); explicit tracking provenance, monotonic stop/rejoin generation, and enrollment lock (no `user_field_ts_json`). |
| `entitlements` | Implemented `expected_payout_deadline`, `RewardMetadata` (`VoucherGroup`, `AllowancePoolEligibility`, fulfillment refs), `locked_fields_json`, and `unlinked_holding_ids_json` | Bounded D+1/D+8 overdue payout checks (C6); atomic single-Mac voucher groups with 1A deletion and Q3 purge; clean non-timestamp field locks and formerly-limited pool history (no `user_field_ts_json`). |
| `user_profile` | Implemented `daytime_reminder_hour`; removed `primary_reminder_device` and sync metadata | Single-Mac profile with quiet hours and designated daytime hour for date-only deadlines (C3/C5). |
| `local_kv` | Local cursors & `selection_generation` only | Stores `cursor:live:<streamKey>`, `cursor:backfill:<streamKey>`, and `selection_generation` (no CloudKit state or upload/delete outboxes). |

### 3.3 Typed JSON Column Contracts

Contracts below reflect the structs in `DealRadarCore/Domain/`, with remaining **Target extensions** explicitly annotated.

```swift
public struct OfferEntry: Codable, Hashable, Sendable {
    public let kind: EntryKind           // .url | .passphrase
    public let value: String             // normalized destination; preserves query params & case
    // Read-only properties project ranked source contributions:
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
    public let note: String              // bounded raw excerpt / community report (capped at 2 KB)
    public let assetHash: String?        // optional local AttachmentRef.sha256 for poster/image inspection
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

/// Stored in `offers.fit_json` (AI-owned unless field-locked in `user_field_ts_json`).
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

/// Stored in `offers.planning_json` (pre-filled on reminder opt-in; user edits lock via `user_field_ts_json["planning_json"]`).
public struct OfferPlanningRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode?          // .manual | .auto | .none | .unknown
    public var enrollmentCycle: EnrollmentCycle?        // Verified signup frequency; never inferred from reward quota
    public var enrollmentDeadline: String?              // ISO civil date ("YYYY-MM-DD") or UTC instant (preserve date-only vs. timed!)
    public var additionalEnrollmentDeadlines: [String]? // Explicit additional windows; no speculative recurrence
    public var paymentChannel: String?                  // e.g. "BoC Pay 扫码支付"
    public var validWeekdays: [Int]?                    // 1=Mon ... 7=Sun
    public var periodQuota: PeriodQuota?                // {count: 2, period: .monthly, resetDay: 1}
    public var dropSchedule: DropSchedule?
    public var tiers: [SpendTier]?                      // [{threshold: ScaledQuantity, reward: String, highestOnly: Bool}]
}

/// Stored per participation under a kind-qualified slot key (e.g. "drop:2026-12-18@10:00").
public struct OccurrenceState: Codable, Hashable, Sendable {
    public var status: EnrollmentState         // .notEnrolled | .enrolled | .skipped
    public var updatedAt: String
}

/// Stored in `participations.personal_reminders_json` for optional local personal reminder instants (C3).
public struct PersonalReminderTime: Codable, Hashable, Sendable {
    public let id: String
    public var fireAt: String
    public var timeZone: String
    public var enabled: Bool
    public var label: String?
    public var target: PersonalReminderTarget? // .occurrence(stateKey:) | .independentMemo | nil (unbound)
    public var updatedAt: String
    public var deletedAt: String?              // soft-delete tombstone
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
    public let origin: LogOrigin         // .manualMac | .official | .screenshot
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?        // soft-delete tombstone preserved across local merges & reanalysis
}

public struct EntitlementLogEntry: Codable, Hashable, Sendable {
    public let id: String                // UUID (manual) or deterministic UUID from originKey (AI)
    public let originKey: String?        // e.g. "<sourceId>:<blockId>:<kind>" for idempotent AI replay
    public let kind: EntitlementLogKind  // .grant | .use | .balanceCheckpoint | .calibration
    public let deltaMinorUnits: Int64    // ALWAYS SIGNED at scale=2 (grant > 0, use < 0, checkpoint = absolute balance)
    public let unit: MeasureUnit
    public let effectiveAt: String       // ISO-8601 UTC instant
    public let origin: EntitlementOrigin // .manualMac | .official | .airlineAPI
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?        // soft-delete tombstone preserved across local merges & reanalysis
}

public struct EntitlementBucket: Codable, Hashable, Sendable {
    public let label: String             // e.g. "2027-03 到期里程"
    public let quantity: ScaledQuantity  // 0 (.count) when kind == .qualifyingEvaluationCutoff
    public let expiresAt: CivilDate?
    public let kind: AirlineValidityKind // .redeemableExpiry | .qualifyingMilesRolloff | .qualifyingSegmentsRolloff | .qualifyingEvaluationCutoff
    public let batchID: String?
}

public struct AirlineMetadata: Codable, Hashable, Sendable {
    public var programName: String?
    public var memberNumber: String?
    public var eliteTier: String?
    public var qualifyingMiles: ScaledQuantity?    // unit: .miles, scale = 2
    public var qualifyingSegments: ScaledQuantity? // unit: .count, scale = 2 (e.g. 12.5 segments => 1250)
    public var lastRefreshedAt: String?            // ISO-8601 UTC instant (preserved when sessionNeedsReauth flips true)
    public var sessionNeedsReauth: Bool
    public var redeemableVerifiedAt: String?
    public var redeemableInvalidatedAt: String?
    public var calibratedAt: String?
    public var qualifyingEvaluationCutoff: CivilDate?   // explicit unified cycle cutoff (never auto-zeros progress)
    public var tierExpiresAt: CivilDate?                // elite membership tier expiry (strictly distinct from evaluation cutoff)
    public var redeemableBatchesPendingVerification: Bool // stale or contradicted batches are not actionable
    public var accountTimeZone: String?
}

/// Stored in `entitlements.metadata_json` for non-airline entitlements.
public struct RewardMetadata: Codable, Hashable, Sendable {
    public internal(set) var pairing: VoucherPairing? // read-only projection from VoucherGroup
    // Internal VoucherGroup replicated atomically across surviving active members:
    // { revision, members, codes, expiriesByCode, assignments, retiredCodes, hadUnassignedDeletion }
    public var rewardKind: RewardKind?
    public var amountMinorUnits: Int64?
    public var amountUnit: MeasureUnit?
    public var estimatedPayoutDate: String?            // non-authoritative estimate; never schedules D+1/D+8 checks
    public var fulfilledByIds: [String]?
    public var fulfillsIds: [String]?
    public var allowanceEligibility: AllowancePoolEligibility? // .unrestricted | .limitedToLinkedHoldings
}

public struct PendingFactItem: Codable, Hashable, Sendable {
    public let id: String                  // deterministic originKey for the ambiguous receipt
    public let fact: FactReadItem          // validated FactReadItem awaiting Mac confirmation
    public let candidateOfferIds: [String] // candidate campaigns only
    public let candidateEntitlementIds: [String] // distinct pool/voucher targets, never offer IDs
    public let candidatePeriodKeys: [String]
    public let candidateHoldingIds: [String]
    public let candidateSlots: [String]
    public let createdAt: String
}
```

### 3.4 Content-Addressed Attachment Storage (`AttachmentStore`)

- Files live locally at `<LibraryRoot>/attachments/<sha256>.<ext>`.
- Writes stream to `<LibraryRoot>/attachments/.tmp-<uuid>`, call `fsync`, and atomically `rename()` into place.
- Identical media deduplicates automatically by SHA-256; SQLite stores `AttachmentRef` entries on `offers.attachments_json` and `entitlements.attachments_json` (plus optional `assetHash` / `regionBBox` on `OfferEvidence`).
- **Mac permanent originals (B4):** Original-quality copies of all business-relevant attachments (including expired offers, manual photos/documents, and materials supplied by `wx-db`) are retained permanently on Mac, excluding unrelated chat media and disposable processing artifacts. Thumbnails/previews are stored separately from originals. Manual media attachments (`attachMedia`, `attachEntitlementMedia`) commit locally in the same transaction without any remote upload queue and never enqueue Mac AI analysis unless explicitly submitted through Import.

---

## 4. Core Domain Services & Write Invariants

### 4.1 Domain Repositories (GRDB WAL Serialized)

**Command boundaries.** All business writes (`OfferRepository`, `WalletRepository`, `SourceRepository`, `ReceiptConfirmationService`) share one serialized GRDB writer. A command re-reads its targets inside the transaction, validates lifecycle and editor expectations (`WriteConflict`), then commits the affected rows, embedded effects, and local receipt/discovery bookkeeping atomically. Async inference, network I/O, Vision decoding, and UI drafts stay outside that transaction. Use transaction-scoped helpers, never nested `write` calls.

- **Discovery preview & commit:** Discovery builds transient plans. Only preview (`previewDiscovery`) collects per-field differences and blocked changes. It returns the previous and proposed rows using the same owner resolution, field protection, and absorption rules as commit, without writing the lane or rows. `commitDiscovery` commits all cards for one source revision, any matched-target changes, `discovery_results` ownership, and the lane completion flag atomically. Revalidate match inputs and source revision; favorites alone do not invalidate a plan. An interruption at the last write rolls back the entire lane. The captured source ID plus canonical card content produces a deterministic draft ID, independent of array order.
- **Discovery authority:** The discovery commit records `discovered_revision` on its source. Only a newer revision of the latest unambiguous official source can revise unlocked official terms at the same publication instant. A community-only record can accept a delayed poster from the same source and speaker without upgrading its authority. Replace only clear placeholder titles or categories. Issuer correction and absorption persist a consistent eligibility predicate, retaining independently supported partner banks; reading or unlocking it does not reconstruct an earlier predicate.
- **Fact commit (`SourceRepository.commitFacts`):** Revalidates the source revision and proposed matches, then writes all effects, `receipt_facts` rows, applied identities, and lane completion together. Resolve progress kind, amount, expiry, and payout evidence before matching a source-local identity. The fingerprint is a first-pass lookup, not an immutable description of the action. Combine compatible proposals in a source before posting, route conflicting candidate selections to one review, and assign each interchangeable issued voucher one stable unit. Do not count an enumerated set of codes on top of the same quantity. A named period-specific reward can establish a personal owner without creating a tracked participation. Match compatible enrichments back to the original receipt row; a new period, card, or code must not silently reassign a prior decision. Distinct verifiable actions within a block remain distinct even if their amounts are equal. The ledger, pending review, and replay decision use that same identity, independent of wording or the selected offer. Only the fact transaction may apply official enrollment and progress; a single candidate does not turn an abstention into a match. Reanalysis may resolve a pending item but cannot apply the same decision to another campaign. Plan explicit enrollment stubs before dependent facts, independent of extraction order. `confirmPendingCampaignFact` resolves progress or awards without asserting enrollment. `confirmPendingEnrollment` validates the reviewed offer, card, period, and occurrence; its undo reopens only that decision.
- **Pool receipts:** Pool receipts use a dedicated resolver within the fact transaction. A receipt-only fact batch skips offer loading; mixed batches load candidates once. Use stable receipt identity and persist the chosen debit only once; an undo marks that exact log entry deleted. Never use expiry order to guess a pool. A conflicting card, service, or unit is not positive evidence. Re-evaluate membership when the choice is committed, not only when the list was produced. A named but unmatched service cannot fall back to an unrelated advertised pool. A network benefit may be linked to a card issued by a different institution. Dismissing the receipt excludes that fact from automatic replay, even if another candidate later expires.
- **Allowance pool & airline invariants:** An allowance pool explicitly restricted to linked holdings stays restricted after the last unlink (`allowanceEligibility = .limitedToLinkedHoldings` and `unlinked_holding_ids_json` history). An unlink of a nonmember is a no-op, and an explicit scope change overrides older membership. Removing a card does not erase its historical credential scope. A zero or reduced verified airline balance that contradicts the known redeemable expiry batches suspends their reminders pending verification (`redeemableBatchesPendingVerification`), without erasing qualification history.
- **Local optimistic concurrency & `LocalMerge` (`FieldEdits.swift`):** Ordinary edits require an active record and compare an open editor's draft against its original snapshot (`WriteConflict.stale`, `.inactive`, `.invalidQuantity`). Unlocking a field (`unlockOfferField`) requires the exact current field stamp. `FieldClock` keeps sequential local edits strictly ordered even within the same millisecond tick and normalizes ISO-8601 instant comparisons across offsets and fractional seconds. `LocalMerge` provides deterministic, tombstone-preserving local set-union helpers (`mergeProgressLogs`, `mergeEntitlementLogs`, `mergeAttachments`, `mergeEvidence`, `consolidateParticipation`) shared by incoming source enrichment, reanalysis, and offer absorption.
- **Campaign tracking state & deletion undo:** Stopping is not an enrollment state. Stopping tracking clears the future plan and unexecuted personal reminder times but does not erase participation history. Campaign tracking transitions use explicit `offers.tracking_state` (`untracked | auto_tracked | explicit_tracked | explicit_stopped`) alongside `participations.tracking_source` (`none | auto | explicit | stopped`), monotonic `participations.tracking_generation` (invalidating stale editor drafts across stop/rejoin), and `participations.enrollment_locked` (`0 | 1`). Undoing automatic tracking returns to `untracked` rather than `explicit_stopped`, and an official enrollment receipt never doubles as a manual rejoin. A deletion undo (`OfferDeletionUndo`) carries the library session (`undoScope`), offer ID, deletion stamp, and expiry—not an arbitrary callback—so it can run through another repository over the same `DatabaseContainer` but not across sessions or after another deletion.
- **Typed event identities:** `OccurrenceIdentity` and `AirlineEventIdentity` identify the business action, not a list position or notification time. Calendar, pending actions, and notification scheduling select from identified actions independently. A muted item remains countable in Pending Actions. Scheduled notifications derive their target and route from `ActionEventIdentity`; delivery offsets are not separate business actions. Quiet hours and timing apply only to scheduling.

**Repository responsibilities and remaining v1 target behavior:**

- **`OfferRepository`:** `previewDiscovery`, `commitDiscovery`, `applyAIEnrichment`, `appendOfferEvidence`, `mergeOffers` (flat evidence absorption + downstream reconciliation), `splitEvidence` (extracts selected `sourceId`s into a new offer and records split constraints), `updateOfferFields` (sets per-field timestamp in `user_field_ts_json`, locking edited fields against AI overwrite), `unlockOfferField` (removes the field lock from `user_field_ts_json`), `updateUserNotes`, `saveOnDemandSummary`, `setDismissed` (preserves favorite and personal records), `setFitOverride`, `setFavorite`, `attachMedia`, `softDeleteOffer`, `performUndo`, `restoreOffer` (clears `deleted_at = NULL` after matching `OfferDeletionUndo.deletionStamp == offer.deletedAt`, and triggers plan/reminder recomputation), `purgeExpiredTrash` (hard-deletes 30-day expired trash offers together with linked `participations` and independently trashed `entitlements`, while preserving active independent owned `entitlements` and shared attachments), and short-lived in-memory field-scoped Toast undo (5–10 s reversal of only the fields mutated by recent delete/use/skip actions). **Pending v1 kernel targets (M8/M9):** `purgeOffer(id:)`, batch multi-select restore & empty-trash helpers, permanent series-level ignore (distinct from single-offer dismissal and stop tracking), and F5 standalone local JSON/Markdown export.
  - **Material updates:** A newer official source may change unlocked terms. Preview and commit report proposed and protected field changes. Community evidence cannot fill official conditions. Source ownership tolerates title punctuation changes; publication order uses instants, not timestamp spelling. Expired offers stay searchable outside the default feed.
  - **Persistent material-change history (Target, G4 / M8):** When verified new evidence updates a material field (e.g., `deadline`, `benefit`, `cadence`), `OfferRepository` records an `OfferFieldChange` entry in `change_history_json` with the observation date and before/after values while keeping `published_at` fixed at original publication time (never replaced by repost or reanalysis timestamps).
- **`WalletRepository`:** Holdings CRUD (`saveHolding`, `fetchHoldings`, `deleteHolding`); **one-tap `enableTrackingAndReminders`** *(immediately enables tracking with `reminderLevel = .off`, no confirmation sheet, defaulting recurring activities to remaining explicitly scheduled occurrences of the current period without extending past `offer.deadline` or into a new period, recording campaign-level `tracked_at` once, and never overwriting an existing reminder choice on repeated taps)*; `stopTracking` *(ends future plans and clears unexecuted `personal_reminders_json` while keeping unsettled prior periods and history actionable)*; `confirmEnrollment`; per-occurrence `changeOccurrence` *(re-validating record, period/occurrence, and current state before commit)*; `savePersonalReminder`; `setReminderLevel` (`off | normal`, plus `must_grab` for timed drops only); `recordPeriodQuotaUse`; `recordManualProgress` (requires editor baseline; includes confirmed screenshots); `softDeleteProgressSnapshot` (keyed by deterministic `ParticipationID`); `grantEntitlements` (idempotent by `entitlements.origin_key`, closing linked `claimable` entitlements when `award_delivered` fulfills them, recording cashback/rebate settlements without creating usable vouchers, and enforcing `retiredCodes` against duplicate-SMS resurrection); `pairVoucherCode`, `softDeleteEntitlement`, `restoreEntitlement`, `purgeEntitlement` (atomic `VoucherGroup` replication under strict 1A and Q3 rules); `recordEntitlementUse` / `recordBalanceCheckpoint` *(enforcing uniform `scale = 2` precision across calibration and deduction)*; **atomic `softDeleteEntitlementLog`** *(soft-deletes the use log entry AND restores `entitlement.state` from `.used` back to `.available` and remaining count in one transaction without affecting sibling vouchers in the same `issuance_batch_id`)*; **session-separated `recordAirlineRefresh`** *(updates `metadata_json.sessionNeedsReauth` without writing a `0` or duplicate stale balance log when login has expired, and flags `redeemableBatchesPendingVerification` on manual calibration)*; `setHoldingLink`, `setAllowancePoolEligibility`, `setEntitlementMuted`, `attachEntitlementMedia`, and `fetchNotificationSnapshot` (single atomic read transaction for `NotificationReconciler`).
- **`SourceRepository` & `ReceiptConfirmationService`:** Initialize live and history cursors together, never treating a missing history start as completion. `captureSource` advances the stream cursor in the same transaction. `updateAttachmentRetry` handles delayed `.icloud` attachments. `commitFacts` atomically commits effects and `receipt_facts` rows. `ReceiptConfirmationService` handles campaign, pool, and voucher review confirmations, dismissals, and session/version-guarded undo.

**Flat offer consolidation invariants (no parent-pointer chains):**
1. **Flat evidence absorption (`mergeOffers(source: B, into: A)`):**
   - **Pre-merge provenance & personal-state reconciliation:** Evaluate whether A and B carry official evidence *before* unioning `evidence_json` so official-over-community field precedence remains accurate. Reconcile personal fields (`is_favorite`, dismissal state, `user_notes`, `user_field_ts_json`, `tracked_at` via `applyMergedTracking`) across both records before deleting B. Conflicting notes require an explicit `userNotes` resolution; generic field choices cannot override them. Otherwise abort the merge and preserve both rows.
   - Unions B's `evidence_json`, `entries_json` (deduplicated via `EntryNormalizer`), `attachments_json`, `source_ids_json`, and `entity_keys_json` into A via `LocalMerge`.
   - Promotes richer non-user-locked fields (e.g., filling `nil` `deadline`/`cadence`/`path` or replacing informal community summaries with official article fields whenever the field key is absent from merged `user_field_ts_json`).
   - Re-points `entitlements.linked_offer_id` from B to A (keeping `linked_holding_ids_json` consistent). For each `participation` on B, computes the deterministic ID under A: if absent on A, moves it under A's deterministic ID; if already present on A, consolidates both rows via `LocalMerge.consolidateParticipation` before removing B's row.
   - Re-points `discovery_results` and `receipt_facts` from B to A and hard-deletes B in the same transaction.
2. **Evidence split (`splitEvidence(from: A, sourceIds: S)`):**
   - Moves evidence, entries, and attachments tagged with `sourceId ∈ S` out of A into a newly created Offer C (seeded from the extracted source material or re-discovered card), records `A` ↔ `C` in `split_from_ids_json` and `S` in `A.split_from_source_ids_json`, so neither `Match` nor reanalysis ever re-merges them.
   - Moves uniquely sourced participations (remapping deterministic IDs), grants, `discovery_results`, and local `receipt_facts` references atomically. Rejects an empty remainder, mixed personal ownership, or a settlement spanning both sides before changing either offer. Recomputes current provider association (`provider_keys_json`) separately from historical match keys (`entity_keys_json`).
3. **Zero read-path recursion:** Every feed query, detail view, and `LocalSearchEngine` index reads active `offers` directly (`deleted_at IS NULL`) with no root-chain traversal, no zombie children on deletion, and always-current display fields.

**Transaction contract:** No network I/O, Vision processing, or file copying runs inside a GRDB write transaction. Every business mutation commits its affected rows, embedded arrays, `VoucherGroup` replicas, and local receipt/discovery bookkeeping atomically in one SQLite WAL transaction.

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

Discovery and backfill share an exclusive expiry cutoff. Apply day-only deadlines in the campaign time zone. Recheck personal reminders after quiet-hour deferral. Unknown enrollment modes prompt verification, not a definite signup alarm. Daily and ISO-week periods constrain occurrence expansion; exhausted caps suppress both enrollment and timed drops and reject stale occurrence commands. Aggregate quota actions once per plan, by campaign, holding, and reset period. The action ID, not the date prefix, identifies a use. An explicit date wins over an undated retry; conflicting dates converge to the earliest date within that participation. A shared pool counts once in available totals; redeemed vouchers are not negative pool balances. Undoing the last manual airline calibration re-evaluates verified expiry batches.

- **`IssuerRegistry`:** Normalizes issuer, payment-app, and major co-brand merchant aliases (`招商银行`, `招行信用卡`, `掌上生活` → `cmb`; `中石化` → `sinopec`) to populate `offers.canonical_issuer`, `offers.entity_keys_json`, `holdings.canonical_institution`, and `entitlements.canonical_issuer`.
- **`EntryNormalizer`:** Trims whitespace and trailing slashes, lowercases scheme and host, preserves case-sensitive paths and query parameters, merges identical URLs across text links and Vision-decoded poster `QR#` codes into one `OfferEntry` (`fromPoster = true` when corroborated by a poster QR), and orders `.enrollment`/`.claim` entries ahead of `.lookup`/`.reference`. Deduplication preserves source contributions, so a split can independently recover each label, purpose, poster flag, and preview metadata.
- **`FitEvaluator`:** Evaluates effective eligibility as `offers.fit_override ?? evaluate(fit_json, holdings)`. When `fit_override` is `NULL`, evaluates flat DNF `FitPredicate` clauses (`offers.fit_json`) using Kleene 3-valued logic (`true` → `适用`, `false` → `不适用`, `unknown` → **`待定`**) against normalized `holdings.canonical_institution`. Conjunctive card requirements must hold on one single active `holdings` row. Before `user_profile.catalog_initialized == 1`, missing holdings evaluate to `.unknown` (`待定`); afterward, holding no card at a required bank evaluates to `.false`, while holding another card at that bank evaluates unverified tier/network/product checks to `.unknown` (`待定`). Missing catalog history never proves `new_customer`. Setting `fit_override` (`'eligible'` | `'ineligible'`) lets the user confirm or dismiss a `待定` offer without mutating AI-owned `fit_json`.
  - **Target alignment (A2/G4):** Return structured `FitEvaluation` (`status`, `matchedHoldingIds`, `primaryReason`) so UI displays matched card name (or one name + total matching card count—never a payment recommendation) and states the key reason for `待定`/`不适用`; strictly separate card-issuing `holdings.region` from personal `kind == .region` rows, evaluate primary vs. supplementary card exclusions, and avoid falsely marking a held bank with unrecorded/different networks as `.ineligible` when another card could qualify.
- **Automatic relevance and search scope (`OfferVisibility`):**
  - The shared policy takes the current holdings, not a persistent interest list. Discovery, favorites, global search, and dismissal review share the same dismissal boundary; only the first two are peer browsing scopes.
  - Historical `entity_keys_json` does not drive visibility. The index combines explicit `provider_keys_json` with providers derived from current terms, eligibility, and planning. Relevance is computed automatically from the user's active `holdings` (banks, cards, accounts, payment platforms, memberships, regions) and potentially relevant providers:
    - **Relevant & (`适用` or `待定`):** appears in the default **Discovery (`发现`)** list.
    - **Manually created `+` offers (M5):** offers created manually (`source_type == manual` / no linked institution yet) bypass `isAssociated` filtering and appear directly in the default **Discovery (`发现`)** list so users never lose a record they just created.
    - **Favorites (`收藏`, M5):** hides expired offers (retaining them in search/archive) while retaining favorited ineligible (`不适用`) offers.
    - **Relevant & definitely `不适用` (G4):** excluded from the default `发现` list, accessible via the temporary **`查看不适用`** toggle (not a new tab).
    - **Unlinked genuine offer (G10):** excluded from the default `发现` feed; preserved in `offers` with its sources and exposed in global search labeled **unlinked (`尚未关联`)**.
    - **Per-offer `不感兴趣` (G4) vs. permanent series-level ignore (M8):** Per-offer dismissal persists only on that individual offer (surviving reposts and updates, never generalizing to the issuer, category, or other campaigns). Hidden from ordinary browsing, searches, favorite counts, and expansion counts, with a secondary review/restore entry. Preserves `is_favorite` while hidden so restoring a dismissed favorite returns it to **Favorites (`收藏`)**. Permanent series-level ignore is a separate scope suppressing future promotional resurfacing for that series while keeping confirmed personal participation and owned benefits intact (**Q1**).
- **`BalanceCalculator`:**
  - *Progress snapshots (`participations.logs_json`, excluding `deletedAt != nil`):* Progress is stored as a chronological snapshot timeline. Headline selection picks the latest active snapshot by `cutoffDate` (falling back to `createdAt`), while enforcing that an older official `cutoffDate` or an undated official snapshot (`cutoffDate == nil`) never displaces a newer manual correction. `isRemainingGap` displays directly without fabricating attained totals; `isAchieved` leaves `value` nil unless an exact amount was observed; `progressKind` keeps incremental `delta` separate from cumulative `total`. Add independent, later, dated increments with comparable units only once. A covering total replaces them; incomparable increments stay separate.
  - *Entitlement balances (`entitlements.logs_json`, excluding `deletedAt != nil`):* All `deltaMinorUnits` are **signed** (`grant > 0`, `use < 0`, `balanceCheckpoint`/`calibration` = absolute balance) at uniform `scale = 2` (enforced identically across balance calibration and usage deduction so inputs exceeding two decimal places cannot save a rounded-zero available balance; supports `3.5`-point shared pool balances). Remaining balance sorts active entries by `(effectiveAt, createdAt, id)`, picks the latest `balanceCheckpoint`/`calibration` baseline, ignores any `use`/`grant` sharing that baseline's non-nil `sourceId` (**same-source dominance**), and adds signed `deltaMinorUnits` of strictly subsequent entries from other sources. Multi-card shared pools share one `entitlement_id` referenced via `linked_holding_ids_json`, display the same balance under every linked card (labeled with the count of sharing cards), count once, and remain in active/available status showing `0` when exhausted (M6, for convenient calibration and ledger inspection). Wallet recognizes `fulfilled` (`已兑现`) and `credited` (`已入账`) settlement states alongside `promised`, `claimable`, `available`, `used`, and `expired`. Ordinary allowance pools store current balance and optional manual `expires_at` (no auto-reset/carryover math); airline accounts keep **redeemable miles**, **qualifying miles**, and **qualifying segments** independent and share one verified `buckets_json` / `metadata_json` dataset between Wallet and the airline Member Account panel (separating redeemable expiry batches, qualifying rolling roll-offs, explicit unified evaluation cutoffs, and elite tier validity—never implying whole-account expiry, never deducting qualifying changes from redeemable miles, never auto-zeroing on an evaluation cutoff, and never guessing dates when validity data is missing, login is expired, or the balance was manually calibrated).
- **In-App Search (`LocalSearchEngine`, M4):**
  - Runs entirely offline in memory on Mac in 1–3 ms across personal library sizes (1,000–5,000 records), indexing current user-edited visible values and combining Apple `NLTokenizer`, `CFStringTransform` (Pinyin full/initial and Simplified/Traditional normalization), `IssuerRegistry` aliases, and a compact domain synonym table, paired with toolbar inline SwiftUI `.searchable(tokens:suggestedTokens:)`.
  - **4 core Discovery filter dimensions & temporary filters only (G10 / M4):** Streamlined to **4 core dimensions** (`institution`, `category`, `favorite`, `eligibility` + temporary `查看不适用` toggle). No saving, naming, or managing persistent queries. Preserve active temporary filters across time/institution mode switches, scope expansion (`收藏` → `发现`), and return from global search; start independent searches fresh.
  - **Unified scope boundaries (Target alignment over offers-only baseline):** One toolbar inline search field starts in the current scope (`发现` or `收藏`, strictly enforcing institution scope across profiles, offers, and entitlements inside an institution view); from `收藏`, show the deduplicated count of additional visible matches in `发现` with one-step expansion (never counting or expanding to dismissed offers). Explicitly switching to global (or pressing `⌘K`) carries the query across Discovery, Tracking, Wallet entitlements, Holdings/Cards, and unlinked (`尚未关联`) offers. Dismissed offers stay excluded from ordinary search results while their independent participation and entitlement facts remain searchable.
  - *(System `CoreSpotlight` / `⌘Space` indexing and natural-language AI Q&A **A6** defer to v1.1.)*
- **Pending Action Summary (`PendingActionPlanner.plan(...)` — decoupled from OS notifications, M1/M2):**
  - Derived directly from local business records (independent of `reminder_level`, `entitlement.muted`, and OS notification permission).
  - **4 fixed sections (M2):** 3 counted action sections (**Needs Confirmation / `待确认`**, **Expiring Wallet Items / `临期权益`**, **Tracked Deadlines & Drops / `报名与开抢`**) plus a **4th non-counted section (`Active Progress / 进行中进度 · 不计入角标`)** for honest dated progress context *(target extension on `PendingActionPlanner`)*.
  - Covers a **7-day lookahead window**: tracked enrollment deadlines and timed openings (including tracked `待定` / `fit == .pending` occurrences counted in Section 3 and `badgeCount` with an explicit verification prompt per M1, while excluding offers explicitly overridden to `不适用` without altering owned entitlements), explicitly dated wallet expiries and claim deadlines, verified airline redeemable mile expiry batches, **reliable airline qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs**, plus unresolved receipt confirmations (`receipt_facts`). Progress snapshots, ordinary waiting for payout, and operational errors do **not** increment the badge count.
  - **Same-date airline qualifying consolidation & no-false-alarm guard:** When reliable qualifying miles and qualifying segments for the **same airline account** fall on the **same local calendar date** (rolling roll-offs or unified evaluation cutoff), merge them into **1 pending item** and **1 badge count**; count redeemable mile expiry **separately**, even on the same date. Exclude missing validity data, stale expired-login snapshots (`sessionNeedsReauth == true`), and manually calibrated accounts (`redeemableBatchesPendingVerification == true`) from guessing or generating false pending items.
  - The entry badge counts every distinct actionable item in the first 3 sections, deduplicated by `ActionEventIdentity` across sections, shared cards, and reminder times.
- **Scheduled-Only Mac Notifications (`CalendarPlanner.planReminders(...)` & `NotificationReconciler.reconcile(...)`, M1/M3/M7):**
  - **No instant alerts (C1/C6):** Achievement, claim opening, and payout updates mutate underlying records without firing instant notifications; dated claim rights alert through normal wallet expiry rules.
  - **Tracking Calendar scope (`CalendarPlanner.trackingWorkspace`, M7):** Includes tracked occurrences (enrollment windows and timed drops), campaign deadlines, active personal reminders, linked campaign claim deadlines, and non-binding `estimatedPayoutDate` (`预计发放 · 仅供参考`, visually distinguished from actionable deadlines), while excluding unrelated Wallet/Airline expiries.
  - **Reminder levels (C3/C4):** Ordinary tracked activities offer **Off / On** (`off` / `normal`) only; only timed drops add **`must_grab` (`必抢`)**, scheduled with `.timeSensitive` interruption level and exempt from quiet hours. One-tap Tracking always defaults reminders to **Off**; opting in later does not alter enrollment status. Tracked `待定` (`fit == .pending`) offers are permitted to opt into official signup/deadline/drop reminders with an explicit verification prompt (M1).
  - **Three normal scheduled triggers + bounded overdue payout checks + independent additive personal reminder times:**
    1. **Wallet expiry & airline validity (automatic, Q1 / C5):** Dated `entitlements` (`expires_at`), `claim_unlocked` deadlines, verified airline redeemable mile expiry batches, and **reliable airline qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs** at **7 days and 1 day before** (skipping leads already in the past, honoring date-only daytime rules and `entitlement.muted == true`). Merge same-account same-local-calendar-date qualifying miles and segments into **1 merged 7d/1d reminder plan** while scheduling redeemable mile expiry **separately**. Never guess or schedule alerts from missing validity data, stale expired-login snapshots, or manually calibrated balances, and never conflate evaluation cutoffs with membership tier expiry or automatic zeroing. Shared pools alert once.
    2. **Tracked campaign signup / deadline (opt-in after Track, M3):** Confirmation pre-filled by `Extract(Planning)` with **fixed rule leads of `1 day` and `1 hour` before** for exact timed deadlines (no per-campaign custom lead-offset editor); remaining prompts cancel once enrolled, completed, or skipped (evaluating enrollment windows independently from future timed drops so skipping a future drop never closes an open enrollment window). **Date-only deadlines (C3/C5):** use the activity's local calendar date and a designated daytime reminder hour (`user_profile.daytime_reminder_hour`, default 10:00)—**never fabricate a cutoff hour (such as 18:00) or a 1-hour lead**.
    3. **Timed drop (opt-in after Track):** **10 minutes before** opening (`DropSchedule` in its governing timezone), bounded strictly by current period end, `offer.deadline`, remaining `periodQuota`, and per-occurrence skip/confirm state, and never fabricating occurrences when `weekdays` or `dayOfMonth` is nil.
    4. **Bounded overdue payout checks (C6):** Only when an explicit **official latest payout deadline** (`expected_payout_deadline`; an estimate is never a deadline) exists for an unconfirmed `state == 'promised'` reward, schedule at most **2 checks: D+1 and D+8** (next day and 7 days after the first check), canceling immediately once resolved.
    5. **Independent additive personal reminder times (C3 / M3):** Users may save future personal reminder instants in `participations.personal_reminders_json` (validated in the activity's governing timezone, stored separately from official terms). Each entry carries its own independent `enabled` flag, is **preserved when campaign `reminder_level` turns `.off`** (cleared only on `stopTracking`), runs **alongside** rule-based reminders with **10-minute deduplication** against post-quiet-hour rule fire times, and renders collapsed as a secondary option when an official rule plan already exists. Bound times close with their occurrence, while explicit `.independentMemo` reminders survive. Charge a quota use to the actual action date in the governing zone, not the start of the tracking period. Suppress new ineligible actions without hiding confirmed history.
  - **Quiet hours (C7):** Configurable quiet hours (`user_profile.quiet_start_hour`–`quiet_end_hour`, default 23:00–08:00; `must_grab` exempt). Ordinary reminders inside quiet hours defer to `quietEndHour:00` only if still before their deadline. For ordinary enabled timed drops inside quiet hours that cannot defer before opening, notify **once before quiet hours** (`quietStart - 10m`) when still in the future; skip silently if that moment has already passed.
  - **Atomic single-snapshot reconciliation & tap-to-open:** `NotificationReconciler.reconcile(...)` reads offers, participations, entitlements (with `projectVoucherGroups` applied), holdings, and `user_profile` in **one atomic SQLite snapshot** (`WalletRepository.fetchNotificationSnapshot()`), then diffs `UNUserNotificationCenter` pending requests across managed prefixes (`wallet:`, `airline:`, `occ:`, `payout:`) by stable ID `"\(eventIdentity.stableID):\(offsetLabel)"`, never delivering expired tasks. No device-routing enums (`PrimaryReminderDevice` / `ReminderDeviceRole`) and no iOS 60-request cap exist. Each request embeds typed `routingUserInfo` (`kind`, `targetRecordID`, `eventStableID`, optional `periodKey`, `occurrenceStateKey`, `airlineLocalDate`, `airlineEventKind`, `governingTimeZoneID`) so tapping opens the exact target record/period/occurrence directly (no lock-screen progress-entry forms, no digest notifications, no notification-history table).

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
  2. **Local AI one-time-link gate (`LinkSafetyCodec`):** Inspects the URL and surrounding message context via `d3-flash-oQ4e` `/v1/decisions` (`predicate`, with `thinking: off` Chat fallback on remote backfill) to classify one-time / single-use / personalized links. Any unsafe result (`p >= 0.50`), refusal, or decode error fails closed and skips network fetch.
- **`AirlineMileage` (Mac-only):** Uses interactive `WKWebView` login capture and direct `URLSession` JSON replay (`AirlineMileageAPIClient` + `AirlineMileageAdapters`) to refresh `entitlements(family = 'points_miles_account')` (updating verified balances, redeemable expiry batches, and `metadata_json` qualifying metrics/tier/status). **No assumed upstream validity schema:** per-airline API availability for rolling qualifying batches or explicit unified evaluation cutoffs is not assumed until verified against real airline endpoints—adapters populate only explicitly confirmed fields and leave missing validity unknown rather than guessing. **Session-reauth & calibration separation:** when login expires and no new balance is returned, update `metadata_json.sessionNeedsReauth = true` only, preserving the previous `lastRefreshedAt`, balance, and `buckets_json` as a stale snapshot (suppressing false pending/reminder alarms and never writing a `0` or duplicate stale checkpoint); manual calibration marks redeemable batches pending verification without guessing dates. Airline cookies and tokens reside strictly in the Mac Keychain and never enter SQLite.

### 5.2 Material Preparation, Inference Queue & Operations

- **`VisionPosterAnalyzer`:** Decodes literal square QR payloads (`QR#`) via `VNDetectBarcodesRequest` and passes region locations (withholding semantic URL strings) to the VLM. Full-resolution original posters are always retained in `AttachmentStore` and linked via `offers.attachments_json` + `OfferEvidence.assetHash`/`regionBBox`.
- **`InferenceQueue` (local oMLX hybrid + optional one-time fast backfill API):**
  - **Steady-state live engine:** External co-resident local oMLX (`127.0.0.1`) hybrid stack: **`d3-flash-oQ4e`** (~5.31 GB, Apache-2.0, `/v1/decisions` for `JointGate`, `Match`, and `LinkSafety`) + **`Qwen3.5-4B-8bit`** (~4.93 GB, `/v1/chat/completions` for `Discover`, `FactRead`, `Fit`, `VisualPoster`, `Planning`, and `Summarize`). `OMLXClient` verifies both HTTP health and model presence via `/v1/models`, pausing inference cleanly when unavailable while `sources` continues capturing. Fixed concurrency = **2**.
  - **One-time initial full backfill override:** Because initial `chat.db` history scans cover all available authorized history without a fixed lookback, Onboarding / Settings exposes an optional **temporary remote OpenAI-compatible API endpoint** (`baseURL`, Keychain `apiKey`, `model`, `decisionModel = nil`, concurrency `4–16`) dedicated exclusively to completing the one-time initial backfill quickly. With `decisionModel == nil`, closed-set steps fall back transparently to Chat codecs while preserving identical schemas and `EvidenceGuard` validations. After backfill completes, the override is disabled/cleared and ongoing work runs strictly on local oMLX.
  - **Priority & retry:** Live incoming messages and interactive Mac actions ("AI Summarize", opt-in schedule pre-fill, and single-item / date-range batch reanalysis) jump ahead of backfill (skipping `Fit` extraction for already-expired offers). Transient HTTP errors retry briefly (1–2×) and otherwise leave `sources` `pending` to resume naturally on wake or restart.
- **Mac Operations Center & Consumed Message Log (A10):**
  - Exposes operational health (source authorization, oMLX availability, running/pending queue, pause/resume/cancel, retries, error localization, and necessary operational logs) plus single-item and date-range batch reanalysis controls.
  - **Consumed Message Log (SMS vs. WeChat separated):** Lives inside Operations Center / Settings (also directly reachable from the sidebar health footer and toolbar `More`, never a 4th primary space). Provides mandatory separate top-level tabs for **SMS / iMessage (`短信`)** and **WeChat (`微信 / wx-db`)**, outcome filters (`All` / `Ingested` / `Filtered-Ignored` / `Failed` / `Flagged Error Cases`), per-message inspection (channel, sender/group, received timestamp, expandable original body, consumption verdict `offer_created | source_merged | receipt_linked | filtered_out | failed`, deep link to the affected Offer / Participation / Entitlement record), local error-case flagging (`标记消费错误`: `false_negative`, `false_positive`, `extraction_error`, `merge_or_routing_error`, `receipt_or_progress_error`, `other` + optional `error_note`, persisted locally on `sources` with no cloud upload), and local `.jsonl` export of flagged error cases (channel, sanitized/local raw text, recorded pipeline outcome, linked entity snapshot, user category & note) compatible with offline `EvalFixtures` prompt/pipeline tuning.
  - Renders **collapsible inline issue notices** only in affected locations, linking to cause and recovery; operational errors never enter the business Pending Actions badge. **No in-app per-token/logit raw prompt/output inference debugger** ships in production UI.

### 5.3 Same-Source Ordering & Decoupled Dedup/Attribution Recall

1. **Same-source `JointGate → Discover → FactRead` ordering:** `Discover` and `Fact` stay decoupled at the prompt level. On local oMLX, textual sources first pass through `JointGateCodec` (`d3-flash-oQ4e` `/v1/decisions` predicting `hasOffer` + `hasFact`) so pure noise skips `Qwen3.5-4B-8bit` completely (sources carrying poster attachments always enter `Discover`). On Chat-only remote backfill (`decisionModel == nil`), sources fall back to direct `Discover` + `FactGate(off) → FactRead(b512)`. On any single `sources` row, `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit so mixed "receipt + new offer" messages resolve cleanly.
2. **Decoupled 3-stage dedup/attribution recall (`HardCandidateFilter`):**
   - **Stage 1 — Deterministic entity-set pool:** Query non-deleted offers whose `entity_keys_json` intersects the target's normalized bank/payment/merchant keys (bridging co-brand labels such as `北京银行` vs. `中石化`), excluding explicit debit vs. credit conflicts, conflicting regional branches, `split_from_ids_json`, and `split_from_source_ids_json`. `offerDedup` scopes to overlapping campaign windows / recent 60 days; `factAttribution` widens to recent 120 days and keeps still-active long-running campaigns. A corrected issuer takes precedence over old recall keys.
   - **Stage 2 — Small-pool full pass / Large-pool 5-signal Top-8:** If the pool has **≤ 8 candidates**, send all candidates to `Match` (100% recall). When > 8 candidates exist, rank by 5 independent signals and take Top 8: exact normalized URL/passphrase match (+100), shared numeric fingerprints (`5000`, `200`, `25`, `5%`, +25), same `category` (+15), `NLTokenizer` + CJK 2-gram overlap (+0–30), and deadline/time proximity (+10).
   - **Stage 3 — Calibrated selection (`MatchCodec`):** Invoke `MatchCodec` via `d3-flash-oQ4e` `/v1/decisions` (`choice` with `p >= 0.50` probability gate; Chat `{"match": "A"|"B"|...|"NONE"}` fallback when `decisionModel == nil`). Confirmed discovery matches absorb evidence via `commitDiscovery`; manual consolidation uses `mergeOffers`.
3. `Extract(Fit)` (flat DNF), `VisualPoster` (`QR#`), and dual-guarded `LinkMetadataAdapter` enrich active offers automatically. **`Extract(Planning)`** runs on-demand when the user opts into reminders or edits a tracked schedule on Mac (decoupled from instant one-tap Track). **`SummarizeCodec`** runs only when the user taps "AI Summarize" on an offer detail view. **Batch reanalysis (D3, target UI)** re-runs these codecs over a selected offer or date range in dry-run preview mode (`OfferRepository.previewDiscovery`), requiring confirmation before overwriting non-locked fields.

---

## 6. Local Data Lifecycle, Privacy & Backup Policy

### 6.1 Local-Only Posture & Data Lifecycle

Rewards Filter operates strictly as a single-Mac local application. All structured state lives in one private SQLite WAL database (`~/Library/Application Support/RewardsFilter/library.sqlite`) alongside content-addressed media in `attachments/<sha256>.<ext>`.

- **Zero remote sync:** No CloudKit, no WebDAV, no background remote replication, no outbox queues, and no multi-device conflict engine.
- **Deterministic local merge & edit protection:** `LocalMerge` (in `FieldEdits.swift`) handles local idempotent array deduplication (`mergeProgressLogs`, `mergeEntitlementLogs`, `mergeAttachments`, `mergeEvidence`) and scope consolidation (`consolidateParticipation`) during reanalysis, delayed attachment retries, and offer merges, preserving soft-delete tombstones (`deletedAt`). Explicit per-table local locks protect manual edits from AI overwrites and guard open UI drafts via `WriteConflict`: `offers.tracking_state` + slimmed `offers.user_field_ts_json` (10 AI-editable fields & explicit favorite/dismissed merge markers), `participations.tracking_source` + `tracking_generation` + `enrollment_locked`, and `entitlements.locked_fields_json` + `unlinked_holding_ids_json`.
- **Full 30-day trash & hard-delete lifecycle (B6, Q3, M9):**
  - `softDeleteOffer` and `softDeleteEntitlement` move records to 30-day trash via `deleted_at`, supporting individual and batch multi-select restoration (`restoreOffer`, `restoreEntitlement` clearing `deleted_at = NULL`), single early purge (`purgeOffer(id:)`, `purgeEntitlement(id:)`), and empty trash with confirmation *(noting `purgeOffer(id:)`, batch restore, and empty-trash helpers as pending kernel additions)*.
  - `purgeExpiredTrash` hard-deletes expired `offers` together with linked `participations` while preserving independent owned `entitlements` and shared attachments.
  - `purgeEntitlement` retires linked `receipt_facts` references and atomically shrinks or removes any `VoucherGroup` snapshot under strict 1A/Q3 rules.
- **macOS target & signing posture:** The production macOS app (`DealRadar`, bundle ID `dev.moooyo.rewardsfilter`) is a standard non-sandboxed Xcode target (required for Full Disk Access to `chat.db`) with automatic signing, Mac Keychain storage for airline session tokens and any temporary one-time backfill API key, local `UNUserNotificationCenter` access, and **zero iCloud/CloudKit or App Group entitlements**.

### 6.2 Backup & Recovery Policy (No In-App Backup or Restore)

Under the finalized v1 product scope, **Rewards Filter includes no built-in backup or full-library restore workflow**:

- **Excluded from v1:** No scheduled 7-day SQLite snapshots, no app-managed manual backup or archive export, no backup onboarding or backup settings UI, no pre-restore safety snapshot, and no full-library replacement workflow.
- **What remains independent:** Permanent Mac originals (`AttachmentStore`), short-lived in-memory Toast undo (5–10 s), and 30-day trash recovery remain fully supported. If full-library archival is desired, the user handles it externally (e.g., macOS Time Machine or filesystem backup of `<LibraryRoot>`).

---

## 7. Focused v1 UI Binding & Implementation Plan

Step 4 ships a clean, focused native macOS Liquid Glass SwiftUI app (`DealRadar` + `MenuBarExtra`) with legible opaque content surfaces and zero decorative headers:

- **Three primary spaces:** **Discovery (`发现`)**, **Tracking (`跟踪`)**, and **Wallet (`卡包`)**. There is **no** primary Today home page / tab, **no** separate Holdings destination, and **no** 4th primary space for Operations / Consumed Message Log.
- **macOS workspace (`DealRadar`):**
  - Standard 3-column `NavigationSplitView` with fixed sidebar (**Discovery / Tracking / Wallet**, institution quick-jump groups without in-page pins, plus sidebar health footer linking directly to Settings, Mac Operations Center, and Consumed Message Log).
  - Standard macOS icon-only Back chevron (`<`) with caller-accurate tooltip and VoiceOver label (no iOS text Back titles; M10).
  - **Pending Actions** lives in a temporary toolbar popover (plus persistent `MenuBarExtra` companion for scan/oMLX health, pause/resume, pending count, and quick import); dismissing returns to the exact prior position.
  - Toolbar keeps **Import** (focused v1 Mac Import sheet: paste text, URL, or images/screenshots, with PDF support once a local PDF text/page extractor is wired) separate from **`+` manual creation** (Offer, Tracking, Benefit, Card, Account/Membership; contextual creation from a specific card prefills ownership), and exposes Consumed Message Log / Operations Center via `More`.
  - **No separate trailing Evidence Inspector:** inspect text provenance inline within the detail view (clicking a field highlights its source passage in place, while full-resolution annotated posters may open in a dedicated zoom modal sheet; M10).
  - First use opens **Discovery**; subsequent launches restore the last workspace, selected record, and list position.
- **Focused v1 views & interaction rules:**
  - **Discovery:** 1 clean standard list density; chronological (primary) and institution modes (remembered), plus institution overview opening on that institution's discoveries—non-airline institutions switch in place to Tracking and Cards & Benefits, while **airline institutions** keep only **Offers / Tracking** in the switcher and place a **Member Account** entry beside the institution name (popover anchored cleanly without arrow clipping or toolbar masking; direct to account for a single account, in-panel switcher for multiple accounts; caller context preserved on close). **Exactly two peer scopes (`发现` default, `收藏`)** with automatic relevance, temporary `查看不适用` toggle for relevant-but-ineligible offers, and hidden per-offer `不感兴趣` with secondary review/restore entry (plus permanent series-level ignore as a distinct scope). **Favorites** hides expired offers and retains favorited ineligible offers; **manually created `+` offers** bypass `isAssociated` filtering and appear directly in default Discovery (M5). Light tappable new-offer banner at the top (non-occluding, ID-anchored scroll so background ingestion never displaces the reading row; jump only on tap; no auto-scroll; no pending badge). Clean 3-line rows **led by `benefit`** with **no inline hover action buttons** (actions via context menu and detail; M10): institution, concrete benefit (preserving qualifiers and shared caps), one condition or key `待定`/`不适用` reason, and any imminent action deadline. Keep `title`, matched card name, and total match count in detail, not a separate row in the feed. Annotate material changes in place with date and before/after values without bumping `published_at`.
  - **Tracking:** One-tap `加入跟踪` adds immediately with **no confirmation sheet** and **reminders OFF**, defaulting recurring activities to remaining explicitly scheduled occurrences of the current period. Sorted by **time added to Tracking (newest first)**, **led by `title`** (manual tracking uses the user title as headline); one row per campaign with unsettled periods, rewards, and status inline alongside current progress; stopping future tracking keeps unsettled prior periods actionable; multi-select status filters match any selected status and deduplicate by campaign; **Tracking Calendar** (`CalendarPlanner.trackingWorkspace`, M7) adds month navigation, date-named occurrence actions, and explicit status-filter behavior, showing tracked occurrences, campaign deadlines, active personal reminders, linked campaign claim deadlines, and non-binding `estimatedPayoutDate` (`预计发放 · 仅供参考`) while excluding unrelated Wallet/Airline expiries. Opting into reminders afterward confirms extracted dates/schedules with **fixed `1d`/`1h` rule leads** (`Off / On`, plus `必抢` for timed drops only); independent additive `personal_reminders_json` entries appear collapsed when an official rule plan already exists (M3).
  - **Unified Wallet (`卡包`):** 2 core views (**By Card / Account** default on first use, selecting the first visible item without unwanted mid-list scroll, and **By Expiry**; last view remembered). Manages card, account, and membership profiles alongside linked and independent benefits (unlinked benefits grouped under **Independent Benefits**); cards without recorded benefits render inline in their usual position as compact editable rows opening real profile forms. **By Expiry (M6)** shows strictly dated items with **one row per verified airline `(account, date, kind)` event** (excluding stale expired-login snapshots, missing dates, and unverified calibrations; undated entitlements stay in By Card / Account, sharing one verified batch source with the airline Member Account panel). Shared pools appear under every linked card (labeled with sharing card count), count once, **remain in active/available status showing `0` when exhausted** (M6), enforce `scale = 2` precision parity across calibration and deduction, and show the latest change by default with full ledger on demand. Wallet recognizes `fulfilled` (`已兑现`) and `credited` (`已入账`) settlement states (M6). Single-voucher **`"标记已用"` requires explicit confirmation** both from detail and the credential sheet, with **`"复制券码"` primary on the Mac credential sheet** (M10). Airline accounts separate **redeemable miles**, **qualifying miles**, and **qualifying segments** with same-date event-type separation, dated freshness labels, and honest unknown/stale/calibrated states (distinct from tier expiry, never auto-zeroing).
  - **Pending Actions Summary (toolbar popover, M1/M2):** 4 fixed sections — **3 counted action sections** (**Needs Confirmation** for `receipt_facts` → **Expiring Wallet Items, Claim Deadlines & Verified Airline Validity Cutoffs** → **Tracked Deadlines & Drops** within 7 days, including tracked `待定` occurrences with an explicit verification prompt) plus the **4th non-counted section (`Active Progress / 进行中进度 · 不计入角标`)**. Includes reliable airline qualifying rolling roll-offs and explicit unified evaluation cutoffs (merging same-account same-local-date qualifying miles & segments into 1 item/badge while keeping redeemable expiry separate, and excluding missing data, stale logins, manual calibrations, and `不适用`-overridden offers). Badge counts all distinct actionable items in the first 3 sections even when muted or reminders are off; Active Progress, ordinary payout waiting, and operational errors do not count.
  - **In-app search & local interaction integrity (M4/M10):** One toolbar inline `.searchable(tokens:)` field starting in the current scope (enforcing institution scope strictly, indexing user-edited visible values, showing additional visible match count from `收藏` with one-step expansion to `发现`, never to dismissed offers); explicit global switch (`⌘K`) searches Discovery, Tracking, Wallet entitlements, Holdings/Cards, and unlinked (`尚未关联`) offers. **4 core temporary Discovery filter dimensions** (`institution`, `category`, `favorite`, `eligibility` + temporary `查看不适用` toggle; no saved/named queries; returning restores scope, query, filters, and scroll anchor). Guard open drafts against background ingestion via `WriteConflict`, scope Toast undo strictly to mutated fields, re-validate state on confirmation dialogs (hiding live codes immediately when a voucher is used), keep cross-space links to hidden/deleted targets safe (read-only or explicit notice, never silently picking row 1), enforce modal focus trapping / `Esc` step-back (including Settings subpages), Dynamic Type label wrapping, and legible light/dark controls around QR/credential scan surfaces.
  - **Detail views:** Rules explained first with original official text collapsed until requested; official evidence, community reports, and personal notes kept separate; deduplicated `OfferEntry` rows (with dual-guarded OpenGraph preview & QR popover); text evidence highlighted inline with full-resolution annotated posters opening in a dedicated zoom modal sheet (M10); in-place **"I Enrolled (`我已报名`)"** confirmation for currently open tracked occurrences after checking the exact period/occurrence; `ProgressSnapshot` timeline; **"AI Summarize"** and single-item/date-range batch reanalysis.
  - **Inline error notices & Operations Center (A10):** Collapsible inline notices only where affected, linking to cause and recovery; never mixed into business pending badges. Operations Center / Settings hosts **Consumed Message Log** (separate SMS and WeChat tabs, error-case flagging, `.jsonl` export), full 30-day Trash, and F5 standalone JSON/Markdown export.
- **Not in v1:** No institution pins, wallet entitlement favorites, or saved/named queries. Deferred capabilities include extra list densities (G4), `CoreSpotlight` & AI Q&A (A6/G10), natural-language correction (A5), circular WeChat Mini-Program code auto-cropping (`MP#`), customizable pending layouts (G6), extra wallet views (G8), multi-batch import regrouping & draft recovery (G13), independent comparison windows, continuous single-key review mode, and global clipboard shortcuts (G2/G15).

See the [interactive design reference](design/index.html) and [walkthrough](design/README.md) for the browser simulation. These are not native release evidence.

### Existing Codebase Reuse vs. Retirement

- **Reuse in v1:** `AirlineMileageAPIClient` + `AirlineMileageAdapters` + `AirlineWebScraper`, `MessagesAdapter` `attributedBody` decoder, `IssuerLogos` asset bundle, `QRCodeRenderer`, and `EvalFixtures/ai_pipeline/` + `scripts/eval_ai_pipeline_4b.py`.
- **Retire before Step 4 release:** Legacy `ios/` companion project artifact (`ios/DealRadarIOS.xcodeproj` and obsolete iOS/WebDAV configuration).

### 4-Step Build Plan

| Step | Status (2026-12-17) | Target Scope | Exit Verification |
|---|---|---|---|
| **Step 1 · `DealRadarCore` Local Mac Kernel** | **Implemented (single-Mac `v1_mac_local`)** | 9 local SQLite tables, field-guarded writes (`WriteConflict`), `LocalMerge`, `receipt_facts` decisions, atomic replicated `VoucherGroup` (1A deletion, Q3 purge), card links, campaign and occurrence identity, targeted undo, typed airline validity events, independent pending and scheduling projections. **Remaining v1 kernel targets:** `offers.change_history_json` (M8), permanent series-level ignore (M8), F5 standalone JSON/Markdown export (M8), `purgeOffer(id:)` / batch restore / empty-trash helpers (M9), `PendingActionPlanner`'s 4th non-counted `Active Progress` projection (M2), structured `FitEvaluation`, multi-entity `LocalSearchEngine` indexing (M4), local `sources` error-case columns & `.jsonl` export for Consumed Message Log, and legacy `ios/DealRadarIOS.xcodeproj` cleanup. | Unit tests (`DealRadarCoreTests`) pass for all invariants: independent per-occurrence confirm/skip within validity & quota; ambiguous multi-pool bank debit & cross-month receipt routing to `receipt_facts`; claim delivery closing `claimable` rights and cashback creating no voucher; atomic `VoucherGroup` pairing, 1A assigned retirement / unassigned non-auto-pair, trash restore, and Q3 last-member purge; atomic single-voucher undo restoring `.available`; `scale = 2` precision enforcement; `PendingActionPlanner` & `CalendarPlanner` same-date airline qualifying consolidation with zero false alarms on missing/stale/calibrated accounts and tracked `待定` verification counting; `LocalSearchEngine` scope and dismissal rules |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | **Implemented** | Discovery plans commit atomically with their lane marker; ambiguous shared-pool facts require confirmation; missing airline observations do not create balance checkpoints. Remaining: real upstream data verification, batch reanalysis UI, and ambiguous cross-month periods. | Passes `DealRadarStep2Tests` and `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py` with 0 safety violations, 0 wrong primary QR actions, and verified dual-guarded OG fallback; airline expired-session test preserves prior balance & timestamp; batch reanalysis diff preview honors `user_field_ts_json`, splits, and `originKey` idempotency |
| **Step 3 · Scheduled Mac Notifications & Pending Projections** | **Implemented in kernel; live delivery check pending** | Atomic single-snapshot `NotificationReconciler.reconcile(...)` over `WalletRepository.fetchNotificationSnapshot()` with typed routing metadata, fixed `1d`/`1h` rule leads, date-only daytime reminders, quiet-hour deferral & pre-alerts for ordinary timed drops, `.timeSensitive` `must_grab`, D+1/D+8 overdue payout checks, tracked `待定` opt-in support, and independent additive local personal reminder deduplication. | Deterministic planner & reconciler tests pass (date-only, quiet-hour pre-alert, D+1/D+8 overdue check, personal reminder independence & 10m dedup, single-snapshot voucher projection consistency); live `UNUserNotificationCenter` delivery and tap-to-open verified in the signed macOS app target |
| **Step 4 · Focused Native macOS UI** | **Synthetic [preview](../native-preview/README.md) only** | Build `WorkspaceStores` and macOS `DealRadar` app + `MenuBarExtra` (non-sandboxed Xcode target, automatic signing, zero CloudKit or App Group entitlements) implementing the 3 primary spaces (Discovery / Tracking / Wallet), unified `卡包` (with Independent Benefits, zero-balance active shared pools, `fulfilled`/`credited` states, `By Expiry` per-event rows & shared airline batch source), airline institution **Member Account** popover (single-account direct / multi-account switcher), 4-section Pending Actions toolbar popover, automatic relevance + `发现`/`收藏` (manual `+` offers directly visible, Favorites hiding expired), newest-first Tracking with one-tap add & scoped Tracking Calendar, inline text evidence + dedicated poster zoom modal (no trailing inspector), icon-only Back chevron (`<`), `benefit`-led 3-line Discovery rows without inline hover buttons, confirmed single-voucher `"标记已用"` + `"复制券码"` primary, focused Mac Import sheet, Mac Operations Center with **Consumed Message Log** (SMS vs. WeChat tabs, error-case flagging, `.jsonl` export; no per-token/logit inference debugger), toolbar inline `.searchable(tokens:)` with 4 core Discovery filter dimensions, full 30-day Trash, F5 JSON/Markdown export, local draft/stale-confirmation/accessibility polish, and zero backup/restore dependencies; retire legacy `ios/DealRadarIOS.xcodeproj` | `DealRadar` (macOS) builds cleanly via Xcode and passes end-to-end live `chat.db` scan, optional one-time fast backfill, airline API refresh (against verified upstream endpoints), scheduled Mac reminders, Pending Actions badge/popover, Consumed Message Log error-case `.jsonl` export, batch reanalysis, and manual workflow checks |
