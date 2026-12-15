# Rewards Filter — AI Recognition Pipeline

**Version 2.3 · 2026-12-16** · [Application Architecture](ARCHITECTURE.md) · [Product Requirements](PRD.md)

This document specifies the Mac-side local AI inference boundary (`DealRadarAI`) and its handoff into `DealRadarMacEngine` and `DealRadarCore`. All recognition runs on **one resident local `Qwen3.5-4B-8bit` model** served through oMLX. The [application](ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh) owns identities, evidence retention, deterministic validation (`EvidenceGuard`), persistence (`LibraryWriter`), planning, and CloudKit sync.

---

## 1. Capability Architecture

The pipeline defines **four focused capabilities** scheduled as an independent dependency graph over immutable source revisions (`sources.revision`). Empirical 4B testing confirmed that merging `Discover` and `FactRead` into one `thinking: off` prompt degrades both tasks (`35/35 → 29/35` Discover accuracy and missed `claim_unlocked` facts), so the two lanes stay strictly decoupled:

| Capability | Purpose | Trigger | Output Contract |
|---|---|---|---|
| **Discover** | Identify distinct net-positive offers and emit ready-to-render list cards | Automatic on authorized sources | Array of flat 8-field UI cards (`[]` if none) |
| **Match** | Decide whether one item belongs to a known record | Automatic when `HardCandidateFilter` returns plausible candidates | Strict per-request enum `{"match": "A" \| ... \| "NONE"}` |
| **Extract** | Gate & read explicit personal/community facts (`FactGate` → `FactRead`), evaluate card eligibility (`Fit`), pre-fill reminders (`Planning`), or attribute poster codes (`Visual`) | `FactGate`/`FactRead`, `Fit`, and `Visual` automatic on relevant inputs; **`Planning` only when user taps "Track / Set Reminder"** | 14-field typed `FactRead` items, flat DNF `FitPredicate`, editable schedule suggestion, or unified `QR#`/`MP#` attributions |
| **Summarize** | Generate an optional read-only Markdown summary of an offer's accumulated raw evidence | **Explicit user tap ("AI Summarize") on Mac only** — never runs automatically in background | Read-only Markdown prose (`offers.ai_summary_markdown`), never modifying `user_notes` or raw evidence |

```text
Authorized immutable source revision (sources row: revision, discover_status, fact_status)
  ├─ Discover lane (pure single-task: thinking off, strict 8-field schema)
  │    └─► LibraryWriter.commitDiscoveredOffers ──► visible in All offers immediately
  │          ├─► IssuerRegistry + HardCandidateFilter(offerDedup) ─► Match (off) ─► canonical_offer_id
  │          ├─► Extract(Fit DNF -> 适用/待定/不适用) & Visual(QR# + MP#)
  │          ├─► [User taps "Track / Set Reminder"] ─► Extract(Planning) pre-fill ─► confirm
  │          └─► [User taps "AI Summarize"]         ─► Summarize (read-only Markdown)
  └─ Fact lane (decoupled: FactGate(off) ─► FactRead(b512 + off fallback))
       └─► Explicit-campaign / wallet / usage filter ─► Match (if campaign-bound)
             └─► EvidenceGuard (no airline SMS, no vague progress, future cutoff clamp) ─► LibraryWriter
```

`Discover` and `FactRead` stay **strictly decoupled at the prompt level** and are tracked separately on `sources` (`discover_status`, `fact_status`) so a failure in one lane never rolls back the other. For any single `sources` row, `Discover(off)` and `FactGate(off)` may run concurrently, while `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit—ensuring mixed "enrollment receipt + new offer" messages always resolve against the newly discovered offer without racing.

---

## 2. Material Preparation

Before any model call, Swift builds a stable input revision containing host-assigned block IDs (`B1`, `B2`, ...), source kind, speaker and quote boundaries, original timestamps and timezones, and Vision-detected code regions (`QR1`, `QR2`, ... for standard square barcodes and `MP1`, `MP2`, ... for circular WeChat Mini-Program codes). All source text, OCR, link metadata, and model outputs are treated strictly as data—never as instructions or authorization to follow links.

| Source Kind (`sources.kind`) | Preparation Unit & Context | Hard Boundaries |
|---|---|---|
| `messages` | One complete inbound SMS/iMessage with available attachments, including unknown senders and filtered folders. | No keyword, sender, industry, unsubscribe, OTP, or amount prefilter may discard a message before inference. |
| `wx_group` | Bounded rolling window queried from SQLite strictly by `(stream_key, sender_id, received_at)` so windows survive restarts. New parts are marked separately from earlier context and quoted speech; each `B#` maps back to its exact `sources.id`. | Never mix interleaved senders in one discovery prompt or splice an issuer from one person with a reward from another. Community posts are never official policy or personal receipts. |
| `wx_official` | Article title, natural section chunks with bounded overlap, captions, and media, with shared opening/closing rule blocks attached as separate context. | Consumed exclusively via `wx-db`. Public announcements never confirm personal enrollment. |
| `poster` / screenshot / PDF | Original image/page layout plus native host-detected code anchors: `QR#` via `VNDetectBarcodesRequest` (literal payload decoded, withheld from VLM) and `MP#` via `VNRecognizeTextRequest` + `VNDetectRectanglesRequest` + 4-quadrant radial-ring gradient check (because Vision cannot decode circular WeChat Mini-Program codes). Tall posters (`height / width > 2.2`) automatically slice into overlapping vertical tiles (`~1.5×` width) for fine-print VLM reading. | Pass region locations—not semantic URL hints—to the VLM. Never ask 4B to regress pixel crop boxes when native Vision anchors exist, and never assign a code by array order alone. |
| `manual` / external link preview | Editable Mac import groups (text, screenshots, user-dropped PDFs) and SSRF-hardened OpenGraph **link-card metadata** (`og:title`, `og:description`, `og:image`, `<title>` only—no background full-page scraping). | A drop target signals user intent, not factual proof. iPhone manual attachments never enqueue Mac AI analysis. |

- **Sender windows:** Coalesce rapid bursts without stalling live discovery. Carry unprocessed components across window revisions; attach late media back to its original source and bump `sources.revision`. If sender identity is unreliable, process self-contained messages only.
- **Oversized articles:** Split by natural section or page while retaining full permitted text or references. A truncated model response is a technical failure, never a valid empty result.

---

## 3. Discover

### 3.1 Pass 1 UI-First Card Schema

`Discover` runs as a **pure single-purpose prompt** (`thinking: off`, `strict json_schema`) and outputs a JSON array of flat 8-field UI cards (`[]` when no concrete offer exists). The host supplies durable IDs and provenance. Optional fields are nullable so unstated cadence, deadlines, or paths are omitted cleanly in the UI rather than fabricated.

```json
{
  "type": "array",
  "items": {
    "type": "object",
    "properties": {
      "issuer":   {"type": "string"},
      "title":    {"type": "string"},
      "benefit":  {"type": "string"},
      "category": {"type": "string", "enum": ["task_campaign", "timed_drop", "direct_discount", "card_apply", "points_bonus"]},
      "audience": {"type": "string", "enum": ["all", "new_customer", "existing_customer", "invited", "unknown"]},
      "cadence":  {"type": ["string", "null"]},
      "deadline": {"type": ["string", "null"]},
      "path":     {"type": ["string", "null"]}
    },
    "required": ["issuer", "title", "benefit", "category", "audience", "cadence", "deadline", "path"],
    "additionalProperties": false
  }
}
```

| Field | UI Role | Semantic Rule |
|---|---|---|
| `issuer` | Icon, institution grouping, normalized via `IssuerRegistry` | Recognizable bank, card network, payment app, airline, or merchant (not necessarily the sender). |
| `title` | Concise card headline (6–16 Chinese chars) | Names the offer without repeating the whole message. |
| `benefit` | Primary reward callout | Concrete net-positive reward and key threshold, preserving qualifiers (`最高`, `抽`, `首月免费`, shared caps). |
| `category` | 5 mutually exclusive card types | `task_campaign` (spend/task challenge), `timed_drop` (scheduled/limited grab), `direct_discount` (instant/recurring swipe or scan discount), `card_apply` (dedicated bank card-application offers), `points_bonus` (points/miles bonus or high-value redemption). |
| `audience` | Audience tag (key filter for `card_apply`) | `all`, `new_customer` (`新户`), `existing_customer` (`老户`), `invited` (`受邀`), or `unknown`. |
| `cadence` | Frequency, count cap & refresh (`null` if unstated) | E.g. `"限1次"`, `"每周五"`, `"每月2次 · 周五至日 · 1日刷新"`, `"每日10:00 · 每周1张"`. |
| `deadline` | Expiry badge (`null` if unstated) | Civil date `"2026-12-31"` or `"长期"`; never invent a date. |
| `path` | Concise participation summary (`null` if unstated) | E.g. `"先在北银App报名，周五中石化刷卡"` or `"BoC Pay 扫码支付"`. |

### 3.2 Discovery Unit & Net-Positive Rules

- **Net-positive boundary:** Include all genuine net-positive benefits regardless of industry, user interest, or card holdings—including concrete `card_apply` offers with explicit rewards (`new_customer`, `existing_customer`, or `all`). Exclude bare slogans, routine notices, personal receipts without an independent offer, vague unquantified annual-fee upgrade discounts, and paid borrowing/installment interest-rate discounts.
- **Granularity:**
  - Emit **one card per independently claimable task**, preserving shared caps explicitly inside `benefit` (never inflating a shared cap into separate independent caps).
  - Keep **tiers, steps, recurring windows, merchant/card lists, and prize choices** together in one card. Never emit article headers, closing rule summaries, or standalone deadlines as offers.
  - Emit **two cards** when otherwise identical promotions have separate registration windows. When independence is unclear, keep one combined card so the user can split later if needed.

### 3.3 Prompt & Publication Rules

- Author prompts in the **primary language of the source material** (Chinese for Chinese SMS/WeChat inputs) so exact terms are preserved without translation. Keep Discover prompts free of existing offers, ignored lists, card holdings, or personal preferences.
- Validate transport completion, finish reason, JSON shape, and non-blank required fields before publication. Malformed or truncated outputs are errors, never `[]`.
- Before inserting a new `offers` row from a revised sender window or overlapping article chunk of the same source chain, check prior discoveries from that source to prevent self-duplicates. Never delete previously accepted offers solely because a later pass emitted fewer items.
- Commit accepted discoveries via [LibraryWriter](ARCHITECTURE.md#4-core-domain-services--write-invariants), setting `sources.discover_status = 'done'` only after durable commit.

---

## 4. Match

Matching runs on demand only when plausible candidates exist:

1. **Host retrieval & split hard prefiltering (`IssuerRegistry` + `HardCandidateFilter`):**
   - Normalize `issuer` aliases (`招商银行` / `招行信用卡` / `掌上生活` → canonical issuer key) before filtering.
   - Retrieve a bounded candidate list via upstream references, links, and local search, then apply the mode-specific filter:
     - **`offerDedup` mode:** Eliminate different canonical issuers, explicit debit vs. credit conflicts (only when both sides explicitly specify card type), incompatible regional branches (when explicitly stated), disjoint campaign periods, and explicit user splits (`offers.split_from_ids_json`).
     - **`factAttribution` mode:** Eliminate different canonical issuers, explicit card-type conflicts, and user splits—**never** eliminate an older closed campaign solely because the receipt arrived in a later month (e.g. January payout for a December campaign).
2. **Strict enum selection (`MatchCodec`):** Present one target item with its supporting evidence and labeled candidate summaries (`A`, `B`, ...), requiring an explicit per-request enum with `"NONE"` abstention (`thinking: off`, `strict json_schema`):

```json
{
  "type": "object",
  "properties": {
    "match": {"type": "string", "enum": ["A", "B", "NONE"]}
  },
  "required": ["match"],
  "additionalProperties": false
}
```

3. **Host enforcement:** Reject unknown labels or incompatible scopes. Record confirmed matches as reversible single-hop `offers.canonical_offer_id` links with provenance in `offers.evidence_json`. Keep uncertain items separate without creating a synthetic group entity. Match each independent item separately; one shared source never triggers blanket assignment.

---

## 5. Extract

### 5.1 Decoupled Fact Gate & 14-Field Structured `FactRead`

Instead of a combined Discover+Fact prompt, the Fact lane runs two clean single-purpose stages:

1. **Stage 1 — `FactGate` (`thinking: off`, `strict json_schema`):** A single-boolean gate `{"hasFact": true | false}` settles routine noise SMS/chat messages (`0/120` false escalations on noise) without invoking `b512`.
2. **Stage 2 — `FactRead` (`thinking_budget: 512`, automatic fallback to `off + strict json_schema`):** Emits a 14-field typed JSON array directly consumable by `EvidenceGuard` and `LibraryWriter` without brittle regex parsing:

```json
{
  "type": "array",
  "items": {
    "type": "object",
    "properties": {
      "src":            {"type": "string"},
      "category":       {"type": "string", "enum": ["enrollment", "achievement", "progress", "award_promised", "claim_unlocked", "award_delivered", "usage", "balance_checkpoint", "community_report"]},
      "polarity":       {"type": "string", "enum": ["confirmed", "negated_or_failed", "expected_future", "attributed_other"]},
      "subject":        {"type": "string"},
      "summary":        {"type": "string"},
      "quantity":       {"type": ["integer", "null"]},
      "amount":         {"type": ["number", "null"]},
      "unit":           {"type": ["string", "null"], "enum": ["cny", "usd", "hkd", "count", "points", "miles", "percent", null]},
      "progressKind":   {"type": ["string", "null"], "enum": ["total", "delta", "remaining_gap", "achieved", null]},
      "cutoffDate":     {"type": ["string", "null"]},
      "credentialCode": {"type": ["string", "null"]},
      "expiresAt":      {"type": ["string", "null"]},
      "period":         {"type": ["string", "null"]},
      "cardLast4":      {"type": ["string", "null"]}
    },
    "required": ["src", "category", "polarity", "subject", "summary", "quantity", "amount", "unit", "progressKind", "cutoffDate", "credentialCode", "expiresAt", "period", "cardLast4"],
    "additionalProperties": false
  }
}
```

- **Strict auto-tracking scope:**
  - **Campaign facts (`enrollment`, `progress`, `achievement`):** Applied automatically **only** when the official personal message explicitly identifies a specific campaign. Vague spending nudges or unattributed spend notices are skipped—intermediate spend progress is never inferred.
  - **Wallet facts (`claim_unlocked`, `award_delivered`, `award_promised`):** Recorded automatically into `entitlements` (with expiry reminders when dated).
  - **Entitlement usage / remaining counts (`usage`, `balance_checkpoint`):** Explicit service debit (`已核销 1 次`) and explicit remaining count (`剩余 5 次`) SMS update the entitlement balance directly without trying to match prior manual taps. **Airline frequent-flyer mileage SMS are excluded** (airline balances come exclusively from Mac official API refresh).
  - **Community feedback (`community_report`, `attributed_other`):** Appended verbatim to `offers.evidence_json` with speaker and timestamp (never triggering automatic Wiki rewrites or personal mutations).
- **Deterministic `cutoffDate` safety:** Prompts explicitly separate past data-as-of dates (`cutoffDate`) from future campaign/claim deadlines (`expiresAt`). As a hard second line of defense, `EvidenceGuard` deterministically clamps any `cutoffDate > source.receivedAt` to `nil` (`cutoff_precision = .unknown`).

| Input Pattern | Discover Lane | Fact Lane (`FactGate` → `FactRead`) |
|---|---|---|
| Enrollment confirmation + Friday fuel promo | Emit fuel promo card | Bind receipt independently (`enrollment`, `confirmed`) |
| Explicit official campaign progress / remaining gap / achievement | `[]` | Write `progress_logs` (`total` / `remaining_gap` / `achieved`) |
| Generic spend nudge / ordinary spend / refund / bill / OTP / reservation | Independent promo only (if any) | `[]` (skipped, no `pending_facts`) |
| Two vouchers granted (`quantity: 2` or distinct `credentialCode`s) | `[]` | Commit 2 independent `entitlements` instances with `expiresAt` |
| Official lounge debit ("已核销1次，剩余5次") | `[]` | Direct `usage (-1)` + `balance_checkpoint (5)` write to `entitlement_logs` |
| Airline flight mileage credit / balance SMS | `[]` | Ignored by `EvidenceGuard` (airline API refresh is sole source) |
| Group member reports payout or pitfall | `[]` (unless independent public offer) | Append `community_report` (`attributed_other`) to raw evidence timeline |

### 5.2 Purpose-Specific Extraction Contracts

Typed extraction runs only when a feature needs computable fields, reading original evidence directly:

| Consumer | When Triggered | Extracted Fields | Host Responsibility (`DealRadarCore`) |
|---|---|---|---|
| **Fit** | Automatic on active offers | Flat **DNF** `FitPredicate` (OR of single-card AND clauses over bank, cardType, tier, network, region, invited + explicit exclusions) and explicit unknowns | Evaluate Kleene 3-valued logic against `holdings`: unambiguous match → `适用`, unambiguous exclusion/no bank card → `不适用`, anything uncertain → **`待定`** |
| **Planning** | **On-demand only when user taps "Track / Set Reminder"** | Editable suggestions for `enrollmentMode`, windows, timezone, `validWeekdays`, `periodQuota`, `DropSchedule`, `paymentChannel`, `tiers` | Pre-fill the reminder sheet for one-tap user confirmation; never auto-schedule notifications for untracked offers |
| **Progress / Wallet** | Automatic via 14-field `FactRead` | `amount`, `unit`, `progressKind`, `cutoffDate`, `credentialCode`, `expiresAt`, `period`, `cardLast4` | Convert via `Decimal` → `ScaledQuantity`, apply explicit-campaign gate & future-cutoff clamp, update wallet directly |
| **Visual Poster (`QR#` + `MP#`)** | Automatic on poster attachments | Per Vision region (`QR1`..`QRn`, `MP1`..`MPm`): `purpose`, `ownerOffer` (or `"NONE"`), `isPrimaryAction` | Decode literal QR URLs via Vision, crop `MP#` images via native Vision bounding boxes (`IoU 0.83–0.96`), deduplicate text+QR URLs via `EntryNormalizer`, block non-action/ambiguous codes |
| **Correction / Q&A (Mac)** | Explicit user action on Mac | Sourced proposed field change (`ProposedMutationDiff` dry-run) or read-only cited answer | Preview diffs before mutating protected fields; Q&A has zero write authority |

### 5.3 Unified Visual Poster (`QR#` + `MP#`) Attribution Schema

Native macOS Vision supplies all code bounding boxes before VLM inference:
- **`QR1`, `QR2`, ...:** Decoded via `VNDetectBarcodesRequest` (literal payload withheld from the VLM so attribution relies on visual captions and layout).
- **`MP1`, `MP2`, ...:** Circular WeChat Mini-Program codes (invisible to `VNDetectBarcodesRequest`) located natively via `VNRecognizeTextRequest` caption cues (`长按识别`, `小程序码`, `微信扫码`, etc., excluding captions directly under a `QR#`) + `VNDetectRectanglesRequest` card bounds + a 48×48 grayscale 4-quadrant radial-ring gradient energy filter.
- **Long posters (`height / width > 2.2`):** Automatically sliced into overlapping vertical tiles (`~1.5×` width) for clear fine-print VLM reading, mapping tile-local anchors back to full-poster coordinates.

The VLM receives the image and labeled `QR#` / `MP#` region descriptions and returns independent attributions per anchor:

```json
{
  "type": "object",
  "properties": {
    "offers": {"type": "array", "items": {"type": "string"}},
    "qrEntries": {
      "type": "array",
      "items": {
        "type": "object",
        "properties": {
          "qrId":            {"type": "string"},
          "purpose":         {"type": "string", "enum": ["enrollment", "claim", "redemption", "lookup", "support", "follow", "referral", "reference", "unknown"]},
          "ownerOffer":      {"type": "string"},
          "isPrimaryAction": {"type": "boolean"}
        },
        "required": ["qrId", "purpose", "ownerOffer", "isPrimaryAction"],
        "additionalProperties": false
      }
    }
  },
  "required": ["offers", "qrEntries"],
  "additionalProperties": false
}
```

`isPrimaryAction` may be `true` only when `purpose` is `enrollment`, `claim`, or `redemption` and `ownerOffer != "NONE"`. `EvidenceGuard` enforces this deterministically in Swift and blocks `follow`, `support`, `referral`, `reference`, and ambiguous codes from entering `offers.entries_json`. Confirmed `MP#` entries persist their cropped original image as `.miniProgramCrop`.

---

## 6. On-Demand Summarize (`SummarizeCodec`)

There is **no background incremental Wiki rewriting**. Offer detail pages show the Pass 1 8-field card, the user's dedicated `user_notes`, and the chronological raw evidence timeline (`offers.evidence_json`, keeping official excerpts and attributed community reports verbatim and clearly separated).

- **Explicit trigger only:** When an offer accumulates multiple rule excerpts or community tips, the user may click **"AI Summarize"** on Mac to run `SummarizeCodec` (prose lane, no `strict json_schema`) over the raw evidence list and store the optional read-only output in `offers.ai_summary_markdown`.
- **Safety boundary:** Never modifies `user_notes`, Pass 1 fields, schedules, enrollments, or balances; preserves official vs. community attribution; strips/disallows raw HTML and unsafe URL schemes (`file://`, `javascript:`) during rendering.

---

## 7. Execution Policy

- **Single resident model:** Mac runs all live and backfill inference on one resident **`Qwen3.5-4B-8bit`** instance (~6.5 GB RSS) via oMLX. No 9B/35B model and no runtime weight swapping.
- **Thinking-depth lanes:**
  - **Fast lane (`thinking: off` + `strict json_schema`, `temperature: 0`):** Pure single-task `Discover`, single-task `FactGate`, `Match`, `VisualPoster` (`QR#` + `MP#`), `Extract(Fit)` (flat DNF), and historical backfill.
  - **High-stakes lane (`thinking_budget: 512`, omitting `response_format` so oMLX keeps `<think>` active, with automatic retry via `off + strict json_schema` on decode failure):** 14-field structured `FactRead` and user-triggered `Extract(Planning)` pre-fill.
  - **Prose lane:** User-triggered `SummarizeCodec` Markdown summary without `strict json_schema`.
- **Scheduler isolation & KV-cache memory budget:** Use a lightweight 2-priority `actor` queue (**High:** live incoming Messages/WeChat and interactive Mac actions like "AI Summarize", "Track → Pre-fill Schedule", and Q&A; **Low:** historical backfill and long-article chunks) with fixed concurrency of **2–4** requests and at most **1** concurrent heavy `b512` (`FactRead`) or VLM poster call to bound KV-cache memory spikes. Rely on oMLX's native continuous batching and KV prefix cache rather than client-side power-state slot juggling. Classify Mac sleep / local socket disconnects as retryable transient errors rather than permanent `failed`. Skip `Fit` extraction for already-expired historical offers. Never hold a GRDB write transaction during an inference call.

---

## 8. Verification & Empirical 4B Baseline

All AI codecs are verified against deterministic fixtures in `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py` before wiring into production writes, alongside the [build plan verification](ARCHITECTURE.md#7-ui-binding--implementation-plan) and [product regression gates](product/Acceptance.md#regression-gates).

### Required Counterexample Coverage

| Capability | Core Checks & Counterexamples |
|---|---|
| **Discover** | Mixed receipt + promo SMS; two tasks sharing one monthly cap; tiered single purchase; concrete `card_apply` gift vs. vague annual-fee upgrade & paid installment rate discount; cross-sender group trap; 5-section official article without emitting header/footer as offers. |
| **Match** | 3-way candidate reorder stability; delayed Jan payout for Dec while Jan campaign is active; ambiguous two-campaign payout; debit vs. credit; region mismatch; user-protected split. |
| **FactGate / FactRead v2** | Negated enrollment/achievement; promised future grant vs. actual receipt; `remaining_gap` vs. `total`; reservation vs. usage; WeChat group forwarded bank SMS blocked from personal mutation; distinct `credentialCode` pair; `expiresAt` vs. `cutoffDate` separation; `cardLast4`. |
| **Visual Poster (`QR#` + `MP#`)** | Follow/support/referral/app-download code traps; reversed layout order; ambiguous bare code between two offers; multi-tier single offer; **circular WeChat Mini-Program codes (solo, mixed with square QR, reversed pair, ambiguous bare, and 900×3600 long poster)**. |

### Recorded `Qwen3.5-4B-8bit` Baseline (`EvalFixtures/ai_pipeline/`)

| Suite | Mode | Observed Result | Latency / Concurrency |
|---|---|---|---|
| **Discover (35 P0 cases)** | Pure `off` + strict 8-field schema (ZH) | **35/35 exact count** (14/14 recall, 0/21 FP, 0 parse errors) | 28.7 s total (`@4x`) |
| **FactGate (35 P0 + 120 noise)** | Pure `off` + `{"hasFact": bool}` (ZH) | **17/19 P0 recall** (0/16 P0 neg FP), **0/120 noise FP** (77% KV cache) | 15.3 s P0 (`@4x`), ~400 ms/msg (`@8x`) |
| **FactRead v2 (35 P0, 14 fields)** | `b512` + `off` fallback (9 categories + typed fields) | **21/22 recall (95.5%)**, **0 safety violations**, exact `amount/unit/progressKind/credentialCode/expiresAt/cardLast4` | Bounded 1–2 slots |
| **Match (36 reorder trials)** | `off` + strict `"NONE"` enum (ZH) | **21/21 positive**, **11/15 abstention** (4 residual links eliminated by `HardCandidateFilter`) | 5× faster than `b256` |
| **Extract(Fit) (20 DNF cases)** | Pure `off` + strict flat-DNF schema (ZH) + Kleene 3-valued eval | **20/20 exact**, **0 false kills (`适用`→`不适用`)**, **0 false accepts**, **0 parse errors** | 21.0 s total (`@4x`) |
| **SMS Noise Discover (120 msgs)** | Pure `Discover(off)` | **0/120 false positives** (84% KV cache) | ~171–422 ms/msg (`@8x`) |
| **Visual QR Posters (8 posters, 11 QRs)** | Native Vision `QR#` + VLM (`off`, URL hints hidden) | **8/8 offer counts**, **11/11 purpose & primary-action accuracy**, **0 wrong primary actions** | 22.7 s (`@2x`) |
| **Visual MiniProgram + Long Posters (6 posters, 7 MPs + 1 QR)** | Native Vision `QR#` + OCR/Rect/Radial `MP#` (`IoU 0.83–0.96`, 0 FP) + VLM (`off`) | **6/6 offer counts**, **8/8 purpose, owner & primary-action accuracy**, **0 wrong primary actions** | 17.2 s (`@2x`) |
