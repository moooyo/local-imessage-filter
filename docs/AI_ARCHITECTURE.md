# Rewards Filter — AI Recognition Pipeline

**Version 2.0 · 2026-12-16** · [Application Architecture](ARCHITECTURE.md) · [Product Requirements](PRD.md)

This document specifies the Mac-side local AI inference boundary (`DealRadarAI`) and its handoff into `DealRadarMacEngine` and `DealRadarCore`. All recognition runs on **one resident local `Qwen3.5-4B-8bit` model** served through oMLX. The [application](ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh) owns identities, evidence retention, deterministic validation (`EvidenceGuard`), persistence (`LibraryWriter`), planning, and sync.

---

## 1. Capability Architecture

The pipeline defines **four focused capabilities** scheduled as an independent dependency graph over immutable source revisions:

| Capability | Purpose | Inputs | Output Contract |
|---|---|---|---|
| **Discover** | Identify distinct net-positive offers and emit ready-to-render list cards | Prepared source material only | Array of flat 8-field UI cards (`[]` if none) |
| **Match** | Decide whether one item belongs to a known record | Item, supporting evidence, and host-prefiltered labeled candidates (`A`, `B`, ...) | Strict per-request enum `{"match": "A" \| ... \| "NONE"}` |
| **Extract** | Read personal/community facts (`FactRead`) or structured rules for a specific consumer | Source material + host-assigned `B#`/`QR#` anchors + task-specific context | Typed `FactRead` items, feature extraction payloads, or per-QR poster attributions |
| **Compose** | Maintain optional incremental Markdown explanations | Confirmed evidence links, previous Wiki, and protected user edits | Markdown prose (incremental terms, exceptions, attributed community tips) |

```text
Authorized immutable source revision (sources row: discover_status, fact_status)
  ├─ Discover (fast lane: thinking off)
  │    └─► LibraryWriter.commitDiscoveredOffers ──► visible in All offers immediately
  │          ├─► HardCandidateFilter ─► Match (off) ─► reversible canonical_offer_id link
  │          ├─► Extract (Fit / Planning / Visual QR) on demand
  │          └─► Compose (Markdown Wiki) when followed, imminent, or opened
  └─ FactRead / Extract (independent lane)
       └─► Match known target (or retain in sources.pending_facts_json if ambiguous)
             └─► EvidenceGuard ─► LibraryWriter (participation, progress, wallet, community tips)
```

`Discover` and `FactRead` are scheduled **independently** and tracked separately on `sources` (`discover_status`, `fact_status`). A single message can contain both a personal enrollment receipt and a new promotion; failure in one lane never rolls back or blocks the other.

---

## 2. Material Preparation

Before any model call, Swift builds a stable input revision containing host-assigned block IDs (`B1`, `B2`, ...), source kind, speaker and quote boundaries, original timestamps and timezones, and Vision-detected code regions (`QR1`, `QR2`, ...). All source text, OCR, documents, and model outputs are treated strictly as data—never as instructions or authorization to follow links.

| Source Kind (`sources.kind`) | Preparation Unit & Context | Hard Boundaries |
|---|---|---|
| `messages` | One complete inbound SMS/iMessage with available attachments, including unknown senders and filtered folders. | No keyword, sender, industry, unsubscribe, OTP, or amount prefilter may discard a message before inference. |
| `wx_group` | Bounded rolling window keyed strictly by `(account, group, stable_sender_id)` built in Swift before inference. New parts are marked separately from earlier context and quoted speech. | Never mix interleaved senders in one discovery prompt or splice an issuer from one person with a reward from another. Community posts are never official policy or personal receipts. |
| `wx_official` | Article title, natural section chunks with bounded overlap, captions, and media, with shared opening/closing rule blocks attached as separate context. | Consumed exclusively via `wx-db`. Public announcements never confirm personal enrollment. |
| `poster` / screenshot / PDF | Original image/page layout plus native Apple Vision literal QR payloads and normalized bounding boxes (`QR1`, `QR2`, ...). | Pass region locations—not semantic URL hints—to the VLM. Never assign a QR by array order or visual proximity alone. |
| `manual` / public terms | Editable Mac import groups, explicit user drop targets, and read-only fetched informational pages/PDFs. | A drop target signals user intent, not factual proof. iPhone manual attachments never enqueue Mac AI analysis. |

- **Sender windows:** Coalesce rapid bursts without stalling live discovery. Carry unprocessed components across window revisions; attach late media back to its original source. If sender identity is unreliable, process self-contained messages only.
- **Oversized articles:** Split by natural section or page while retaining full permitted text or references. A truncated model response is a technical failure, never a valid empty result.

---

## 3. Discover

### 3.1 Pass 1 UI-First Card Schema

`Discover` outputs a JSON array of flat 8-field UI cards (`[]` when no concrete offer exists). The host supplies durable IDs and provenance. Optional fields are nullable so unstated cadence, deadlines, or paths are omitted cleanly in the UI rather than fabricated.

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
| `issuer` | Icon, institution grouping, attention filter | Recognizable bank, card network, payment app, airline, or merchant (not necessarily the sender). |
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

**Example:** North Bank offers 5% cashback on fuel and 2% on delivery sharing a 60 CNY monthly cap per card, requiring advance App signup through 2026-12-31:

```json
[
  {"issuer":"北银信用卡","title":"加油消费返现","benefit":"指定加油站刷卡享5%返现（与外卖共享月上限60元）","category":"task_campaign","audience":"all","cadence":"每月","deadline":"2026-12-31","path":"需提前在App报名"},
  {"issuer":"北银信用卡","title":"外卖消费返现","benefit":"指定外卖平台刷卡享2%返现（与加油共享月上限60元）","category":"task_campaign","audience":"all","cadence":"每月","deadline":"2026-12-31","path":"需提前在App报名"}
]
```

### 3.3 Prompt & Publication Rules

- Author prompts in the **primary language of the source material** (Chinese for Chinese SMS/WeChat inputs) so exact terms are preserved without translation. Keep Discover prompts free of existing offers, ignored lists, card holdings, or personal preferences.
- Validate transport completion, finish reason, JSON shape, and non-blank required fields before publication. Malformed or truncated outputs are errors, never `[]`.
- Before inserting a new `offers` row from a revised sender window or overlapping article chunk of the same source chain, check prior discoveries from that source to prevent self-duplicates. Never delete previously accepted offers solely because a later pass emitted fewer items.
- Commit accepted discoveries via [LibraryWriter](ARCHITECTURE.md#4-core-domain-services--write-invariants), setting `sources.discover_status = 'done'` only after durable commit.

---

## 4. Match

Matching runs on demand only when plausible candidates exist:

1. **Host retrieval & hard prefiltering (`HardCandidateFilter`):** Retrieve a bounded candidate list using upstream references, links, and local trigram/FTS search, then deterministically remove candidates that conflict on hard dimensions: different issuer, debit vs. credit mismatch, incompatible regional branch, non-overlapping campaign period, or an explicit user split (`offers.split_from_ids_json`).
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

3. **Host enforcement:** Reject unknown labels or incompatible scopes. Record confirmed matches as reversible `offers.canonical_offer_id` links with provenance in `offers.evidence_json`. Keep uncertain items separate without creating a synthetic group entity. Match each independent item separately; one shared source never triggers blanket assignment.

---

## 5. Extract

### 5.1 Independent Fact Reading (`FactRead`)

`FactRead` reads applicable sources for personal participation, progress, awards, usage, balance updates, and community feedback regardless of follow/ignore state, outputting a compact typed array anchored to host-assigned block IDs (`B1`, `B2`, ...):

```json
{
  "type": "array",
  "items": {
    "type": "object",
    "properties": {
      "src":      {"type": "string"},
      "category": {"type": "string", "enum": ["enrollment", "achievement", "progress", "award_promised", "claim_unlocked", "award_delivered", "usage", "balance_checkpoint", "community_report"]},
      "polarity": {"type": "string", "enum": ["confirmed", "negated_or_failed", "expected_future", "attributed_other"]},
      "subject":  {"type": "string"},
      "summary":  {"type": "string"},
      "quantity": {"type": ["integer", "null"]},
      "value":    {"type": ["string", "null"]},
      "period":   {"type": ["string", "null"]}
    },
    "required": ["src", "category", "polarity", "subject", "summary", "quantity", "value", "period"],
    "additionalProperties": false
  }
}
```

- **9 mutually exclusive categories:** `enrollment`, `achievement`, `progress`, `award_promised`, `claim_unlocked`, `award_delivered` (vouchers and direct cashback), `usage`, `balance_checkpoint`, and `community_report`. Ordinary spend alerts, refunds, bills, OTPs, and service reservations return `[]`.
- **4 polarities:**
  - `confirmed`: unambiguous personal official notice.
  - `negated_or_failed`: explicit failure or cancellation (`未成功报名`, `尚未达标`, `资格已取消`, `领取失败`).
  - `expected_future`: promised upcoming payout (`award_promised`).
  - `attributed_other`: group member reports, tips, or forwarded receipts (`wx_group` may emit only `community_report` + `attributed_other`).

**Combined SMS Fast-Lane Entry:** Because most incoming SMS messages are routine noise, `DiscoverCodec` supports a single fast-lane combined initial read (`{"offers": [...], "facts": [...]}` with `thinking: off` and strict schema). Noise messages settle both lanes in one ~198 ms call; any message with detected personal-fact cues triggers a focused `FactRead(b512)` pass on the same resident model.

| Input Pattern | Discover Lane | Fact Lane |
|---|---|---|
| Enrollment confirmation + Friday fuel promo | Emit fuel promo card | Bind receipt independently (`enrollment`, `confirmed`) |
| Official receipt only, no prior offer | `[]` | Create scoped partial participation once (respecting explicit stops) |
| Two vouchers granted without a known campaign | `[]` | Emit `award_delivered` with `quantity: 2` → 2 distinct wallet instances |
| Group member reports payout or forwards bank SMS | `[]` (unless independent public offer) | Emit `community_report` (`attributed_other`); never mutate personal state |
| Ordinary spend, refund, bill, OTP, or service reservation | Independent promo only (if any) | `[]` |
| Ambiguous personal receipt matching multiple targets | `[]` | Retain in `sources.pending_facts_json` without mutating any candidate |

### 5.2 Purpose-Specific Extraction Contracts

Typed extraction runs only when a feature needs computable fields, reading original evidence rather than generated Wiki prose:

| Consumer | Extracted Fields | Host Responsibility (`DealRadarCore`) |
|---|---|---|
| **Fit** | Card/bank/tier/network/region/invitation predicates (`FitPredicate`) and explicit unknowns | Evaluate Kleene 3-valued logic against `holdings` without combining attributes across two cards |
| **Planning** | `enrollmentMode` (`manual`/`auto`/`none`/`unknown`), enrollment & earning windows, governing timezone, `validWeekdays`, `periodQuota` (`count`/`period`/`resetDay`), structured `DropSchedule` (`cadence`/`hour`/`minute`/`timezone`), `paymentChannel`, `tiers`, limits | Expand finite 14–30 day occurrences, schedule `UNUserNotificationCenter` diffs, never invent deadlines |
| **Progress** | Subject, `period_key`, `goal_key`, observation kind (`total`, `delta`, `remaining_gap`, `achieved`), exact value/unit, `cutoff_at` | Compare cutoffs without asking the model to do arithmetic; render honest gap/manual fallback UI |
| **Wallet** | Payout stage (`award_promised` vs. `claim_unlocked` vs. `award_delivered`), owner, quantity, validity, `buckets_json`, shared pool | Commit into the 6 `entitlements` families, corroborate official usage receipts, flag Q4 offline disputes |
| **Visual QR** | Per Vision region (`QR1`, `QR2`, ...): `purpose`, `ownerOffer` (or `"NONE"`), `isPrimaryAction` | Decode literal URLs via Vision, deduplicate text+QR URLs via `EntryNormalizer`, block non-action/ambiguous codes |
| **Correction / Q&A** | Sourced proposed field change or read-only cited answer | Preview diffs before mutating protected fields; Q&A has zero write authority |

### 5.3 Visual Poster & QR Attribution Schema

Native Apple Vision decodes literal QR payloads and normalized bounding boxes (`QR1`, `QR2`, ...). The VLM receives the poster image and region boxes (with semantic URL strings withheld) and returns independent attributions per code:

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

`isPrimaryAction` may be `true` only when `purpose` is `enrollment`, `claim`, or `redemption` and `ownerOffer != "NONE"`. `EvidenceGuard` enforces this deterministically in Swift and blocks `follow`, `support`, `referral`, `reference`, and ambiguous codes from entering `offers.entries_json`.

---

## 6. Compose

`Compose` generates an optional Markdown Wiki (`offers.wiki_markdown`) summarizing incremental terms, exceptions, steps, and attributed community tips that do not fit on the Pass 1 card.

- **Freshness rule:** Whenever new evidence or a user correction arrives for an offer (even if unfollowed or unopened), the host immediately attaches provenance to `offers.evidence_json` and sets `wiki_stale = 1`. Actual Markdown regeneration is deferred until the offer is followed, imminent, or opened.
- **Safety boundary:** Run without `strict json_schema`. Preserve official vs. community vs. personal attribution, never treat a previous Wiki as independent evidence, and never let `Compose` alter schedules, enrollments, or balances. On failure, keep the Pass 1 fields and last valid Wiki visible.

---

## 7. Execution Policy

- **Single resident model:** Mac runs all live and backfill inference on one resident **`Qwen3.5-4B-8bit`** instance (~6.5 GB RSS) via oMLX. No 9B/35B model and no runtime weight swapping.
- **Thinking-depth lanes:**
  - **Fast lane (`thinking: off` + `strict json_schema`, `temperature: 0`):** All `wx_group` and `wx_official` `Discover`, combined SMS initial read, `Match`, `VisualQR` poster attribution, and historical backfill.
  - **High-stakes lane (`thinking_budget: 512–1024`, omitting `response_format` so oMLX keeps `<think>` active, with automatic retry via `off + strict json_schema` on decode failure):** Focused SMS `FactRead` when personal-fact cues are present, and complex `Extract(Planning)` for followed offers.
  - **Prose lane:** `Compose` Markdown generation without `strict json_schema`.
- **Scheduler isolation & KV-cache batching:** Under a bounded concurrency pool (4–8 slots plugged in, 2–4 on battery), hard-reserve 1–2 slots for live incoming Messages/WeChat and user questions, cap concurrent `b512` calls to 1–2 slots, and group queued backfill/article chunks by capability so oMLX sustains ~78–85% KV prefix-cache hit rates. Skip `Extract` and `Compose` for already-expired historical offers. Never hold a GRDB write transaction during an inference call.

---

## 8. Verification & Empirical 4B Baseline

All AI codecs are verified against deterministic fixtures in `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py` before wiring into production writes, alongside the [build plan verification](ARCHITECTURE.md#7-ui-binding--implementation-plan) and [product regression gates](product/Acceptance.md#regression-gates).

### Required Counterexample Coverage

| Capability | Core Checks & Counterexamples |
|---|---|
| **Discover** | Mixed receipt + promo SMS; two tasks sharing one monthly cap; tiered single purchase; concrete `card_apply` gift vs. vague annual-fee upgrade & paid installment rate discount; cross-sender group trap; 5-section official article without emitting header/footer as offers. |
| **Match** | 3-way candidate reorder stability; delayed Jan payout for Dec while Jan campaign is active; ambiguous two-campaign payout; debit vs. credit; region mismatch; user-protected split. |
| **FactRead / Extract** | Negated enrollment/achievement; promised future grant vs. actual receipt; `remaining_gap` vs. `total`; reservation vs. usage; WeChat group forwarded bank SMS blocked from personal mutation. |
| **Visual QR** | Follow/support/referral/app-download code traps; two offers with reversed QR layout order; ambiguous bare QR centered between two offers; multi-tier single offer. |
| **Compose** | Closing rule block covering multiple offers; revoked condition; exception scoped to one offer; preserved protected user edits. |

### Recorded `Qwen3.5-4B-8bit` Baseline (`EvalFixtures/ai_pipeline/`)

| Suite | Mode | Observed Result | Latency / Concurrency |
|---|---|---|---|
| **Discover (35 P0 cases)** | `off` + strict 8-field schema (ZH) | **35/35 exact count** (14/14 recall, 0/21 FP, 0 parse errors) | 28.7 s total (`@4x`) |
| **Match (36 reorder trials)** | `off` + strict `"NONE"` enum (ZH) | **21/21 positive**, **11/15 abstention** (4 residual links eliminated by `HardCandidateFilter`) | 5× faster than `b256` |
| **FactRead (P0 safety + recall)** | `b512` + `off` fallback (9 categories) | **20/22 recall (90.9%)**, **0 safety violations**, 0 fallbacks | Bounded 1–2 slots |
| **SMS Noise Throughput (120 msgs)** | Combined initial read (`off`) | **0/120 false positives** (`Discover`-only: 0/120 FP @ ~171 ms/msg) | ~198 ms/msg (`@8x`) |
| **Visual Posters (8 posters, 11 QRs)** | Native Vision + VLM (`off`, URL hints hidden) | **8/8 offer counts**, **11/11 QR purpose/owner/primary accuracy**, **0 wrong primary actions** | ~2.5 s/poster (`@2x`) |
