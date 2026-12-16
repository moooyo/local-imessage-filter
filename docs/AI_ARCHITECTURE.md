# Rewards Filter — AI Recognition Pipeline

**v1 Target Specification · 2026-12-16** · [Application Architecture](ARCHITECTURE.md) · [Product Requirements](PRD.md)

This specification defines the Mac-side AI inference boundary (`DealRadarAI`) and its handoff into `DealRadarMacEngine` and `DealRadarCore`. Ongoing live recognition runs strictly on **one externally managed resident local `Qwen3.5-4B-8bit` model** served through oMLX (`127.0.0.1`). For the **one-time initial full history scan** only, the user may optionally configure a fast remote OpenAI-compatible HTTP endpoint running the exact same prompts, schemas, and deterministic guardrails before switching back to local oMLX. The [application](ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh) owns identities, evidence retention, deterministic validation (`EvidenceGuard`), persistence (domain repositories), search, planning, and CloudKit sync.

> **Baseline vs. Target Status (2026-12-16):** The Step 2 SwiftPM codecs (`DealRadarAI`) and orchestration baseline (`DealRadarMacEngine`) are implemented and verified against `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py`. Downstream host-enforcement refinements marked **(Target)** below—such as routing ambiguous multi-pool bank debits and cross-month periods to `receipt_facts`, preserving `ProgressSnapshot.progressKind`, decoupling one-tap Tracking from on-demand `Extract(Planning)`, and wiring date-range batch reanalysis UI—are alignment deltas scheduled ahead of Step 4 app delivery.

---

## 1. Capability Architecture

The pipeline defines **five focused capabilities** scheduled over immutable source revisions (`sources.revision`). `Discover` and `Fact` run as strictly separate prompt lanes (empirical 4B benchmarks confirm single-task prompting maximizes both offer precision and fact recall):

| Capability | Purpose | Trigger | Output Contract |
|---|---|---|---|
| **Discover** | Identify distinct net-positive offers and emit ready-to-render list cards | Automatic on authorized sources (and on-demand reanalysis) | Array of flat 8-field UI cards (`[]` if none) |
| **Match** | Decide whether one item belongs to a known record | Automatic when `HardCandidateFilter` returns plausible candidates | Strict per-request enum `{"match": "A" \| ... \| "NONE"}` |
| **Extract** | Read explicit personal/community facts (`FactGate` → `FactRead`), evaluate card eligibility (`Fit`), pre-fill reminders (`Planning`), or attribute square poster QR codes (`Visual`) | `FactGate`/`FactRead`, `Fit`, and `Visual` automatic on relevant inputs; **`Planning` on-demand when user opts into reminders or edits a tracked schedule on Mac** (never blocking one-tap Track) | 18-field typed `FactRead` items (`issuer` + nullable `campaignName`), flat DNF `FitPredicate`, editable schedule suggestion, or `QR#` attributions |
| **LinkSafety** | Classify whether an extracted URL is a one-time, personalized, or action-triggering link before OpenGraph preview fetch (retained in v1, A9.2) | Automatic on non-action URLs that already passed Swift's deterministic personal-token/SSRF URL guard | Strict `{"isOneTimeOrPersonal": bool}` (fails closed to raw link) |
| **Summarize** | Generate an optional read-only Markdown summary of an offer's accumulated raw evidence | **Explicit user tap ("AI Summarize") on Mac only** | Read-only Markdown prose (`offers.ai_summary_markdown`), never modifying `user_notes` or raw evidence |

*(Natural-language text correction **A5**, Mac AI Q&A **A6**, system `CoreSpotlight` indexing, and circular WeChat Mini-Program code auto-cropping `MP#` are deferred to v1.1. Single-item and date-range batch reanalysis **D3** are retained in v1.)*

```text
Authorized immutable source revision (sources row: revision, discover_status, fact_status)
  ├─ Discover lane (single-task: thinking off, strict 8-field schema)
  │    └─► Transient discovery drafts (no database writes during inference)
  │          ├─► IssuerRegistry(entity_keys) + HardCandidateFilter(offerDedup) ─► Match (off) ─► proposed absorption
  │          ├─► Extract(Fit DNF -> 适用/待定/不适用 + matched cards/reason) & Visual(QR#)
  │          ├─► LinkMetadataAdapter: Swift token/SSRF guard ─► LinkSafety(off) ─► OpenGraph preview (or raw link fallback)
  │          ├─► OfferRepository.commitDiscovery: one transaction for drafts, absorption and lane completion
  │          ├─► [User opts into reminders / edits schedule on Mac] ─► Extract(Planning) pre-fill ─► confirm
  │          └─► [User taps "AI Summarize" on Mac]                  ─► Summarize (read-only Markdown)
  └─ Fact lane (unified for live & backfill: high-recall FactGate(off) -> FactRead(b512))
       └─► Explicit-campaign (campaignName != nil) / wallet / usage filter ─► Match (if campaign-bound)
             └─► EvidenceGuard (unique offer/period/pool, category sign, originKey idempotency, no airline SMS, future cutoff clamp)
                   ├─ unambiguous ─► Repositories
                   └─ ambiguous (offer, period, or bank pool) ─► receipt_facts (Mac Pending Actions popover)
```

`Discover` and `Fact` are tracked independently on `sources` (`discover_status`, `fact_status`) so a failure in one lane never rolls back the other. For any single `sources` row, `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit so mixed "enrollment receipt + new offer" messages resolve against the newly discovered offer without racing.

---

## 2. Material Preparation

Before any model call, Swift builds a stable input revision containing host-assigned block IDs (`B1`, `B2`, ...), source kind, speaker and quote boundaries, original timestamps and timezones, and Vision-detected square QR code regions (`QR1`, `QR2`, ...). All source text, OCR, link metadata, and model outputs are treated strictly as data—never as instructions or authorization to follow links.

| Source Kind (`sources.kind`) | Preparation Unit & Context | Hard Boundaries |
|---|---|---|
| `messages` | One complete inbound SMS/iMessage with available attachments, including unknown senders and filtered folders (keyed by `message.guid`; missing `.icloud` attachments are queued for bounded deferred retry without blocking text). Full business-relevant SMS text is retained (B3). | No keyword, sender, industry, unsubscribe, OTP, or amount prefilter may discard a message before `Discover`. |
| `wx_group` *(future `wx-db`)* | Reserved for `wx-db` pull integration (`sources.sender_id` placeholder) using a **per-group, per-sender rolling window** with quoted speech separated. Store source IDs and necessary excerpts alongside structured results; full originals belong to `wx-db` (B3). | Require a self-contained offer from one sender. Never splice an offer from fragments across different participants, even via replies. Community posts are never official policy or personal receipts; update community feedback in real time (A4) while keeping provenance separate from official terms. |
| `wx_official` *(future `wx-db`)* | Article title, natural section chunks with bounded overlap, captions, and media supplied by `wx-db`, with shared opening/closing rule blocks attached as separate context. | Consumed exclusively via `wx-db` (this app never fetches missing WeChat article bodies or reads WeChat directly). Public announcements never confirm personal enrollment. |
| `poster` / screenshot / PDF | Original full-resolution image/page layout plus native Vision square barcode anchors `QR#` via `VNDetectBarcodesRequest` (literal payload decoded, withheld from VLM). | Pass region locations—not semantic URL hints—to the VLM. Never assign a code by array order alone. Permanently retain full-resolution business originals on Mac and link them in `attachments_json` (B4). |
| `manual` / external link preview | Focused v1 Mac Import sheet submissions (pasted text, links, images, PDFs; full manually submitted text retained) and dual-guarded OpenGraph link-card metadata (`og:title`, `og:description`, `og:image`, `<title>` fetched only after passing both Swift personal-token/SSRF checks and `LinkSafetyCodec`, retaining relevant public web excerpts with retrieval timestamps). | A drop target signals user intent, not factual proof. iPhone manual photo attachments (**A7**) sync as `AttachmentRef` entries and never enqueue Mac AI analysis. No Share Extension or App Group container is used. |

- **Late & delayed attachments:** Late media (including `.icloud` SMS posters captured on deferred 30 s / next-launch retry, capped at 2 attempts) attaches back to its original source and bumps `sources.revision`.
- **Oversized articles:** Split by natural section or page while retaining permitted excerpts or references. A truncated model response is a technical failure, never a valid empty result.

---

## 3. Discover

### 3.1 Pass 1 UI-First Card Schema

`Discover` runs as a single-purpose prompt (`thinking: off`, `strict json_schema`) and outputs a JSON array of flat 8-field UI cards (`[]` when no concrete offer exists). The host supplies durable IDs, `canonical_issuer`, `entity_keys_json`, `attachments_json`, and provenance. Optional fields are nullable so unstated cadence, deadlines, or paths omit cleanly in the UI.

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
| `benefit` | Primary reward callout (leads card summaries, G4) | Concrete net-positive reward and key threshold, preserving qualifiers (`最高`, `抽`, `首月免费`, shared caps). |
| `category` | 5 mutually exclusive card types | `task_campaign` (spend/task challenge), `timed_drop` (scheduled/limited grab), `direct_discount` (instant/recurring swipe or scan discount), `card_apply` (dedicated bank card-application offers), `points_bonus` (points/miles bonus or high-value redemption). |
| `audience` | Audience tag (key filter for `card_apply`) | `all`, `new_customer` (`新户`), `existing_customer` (`老户`), `invited` (`受邀`), or `unknown`. |
| `cadence` | Frequency, count cap & refresh (`null` if unstated) | E.g. `"限1次"`, `"每周五"`, `"每月2次 · 周五至日 · 1日刷新"`, `"每日10:00 · 每周1张"`. |
| `deadline` | Expiry badge (`null` if unstated) | Civil date `"2026-12-31"` or `"长期"`; never invent a date or fabricate a cutoff clock hour for date-only deadlines. |
| `path` | Concise participation summary (`null` if unstated) | E.g. `"先在北银App报名，周五中石化刷卡"` or `"BoC Pay 扫码支付"`. |

### 3.2 Discovery Unit & Net-Positive Rules

- **Net-positive boundary:** Include all genuine net-positive benefits regardless of industry or current card holdings—including concrete `card_apply` offers with explicit rewards (`new_customer`, `existing_customer`, or `all`). Exclude bare slogans, routine notices, personal receipts without an independent offer, vague unquantified annual-fee upgrade discounts, and paid borrowing/installment interest-rate discounts. Generic `"您有一张…待领取"` links without personal codes or completion proof may pass as either `Discover` or `FactRead(claim_unlocked)` as long as no duplicate user task is created.
- **Granularity:**
  - Emit **one card per independently claimable task**, preserving shared caps explicitly inside `benefit`.
  - Keep **tiers, steps, recurring windows, merchant/card lists, and prize choices** together in one card. Never emit article headers, closing rule summaries, or standalone deadlines as offers.
  - Emit **two cards** when otherwise identical promotions have separate registration windows. When independence is unclear, keep one combined card so the user can split evidence later if needed.

### 3.3 Prompt & Publication Rules

- Author prompts in the **primary language of the source material** (Chinese for Chinese SMS/WeChat inputs) so exact terms are preserved without translation. Keep `Discover` prompts completely free of existing offers, dismissed (`不感兴趣`) lists, or card holdings—automatic relevance, eligibility, and per-offer dismissal are evaluated deterministically in `DealRadarCore`.
- Validate transport completion, finish reason, JSON shape, and non-blank required fields before publication. Malformed or truncated outputs are errors, never `[]`.
- Before inserting a new `offers` row from a revised source or overlapping article chunk, check prior discoveries from that source to prevent self-duplicates. Never delete previously accepted offers solely because a later pass emitted fewer items.
- Commit accepted discoveries via [OfferRepository](ARCHITECTURE.md#4-core-domain-services--write-invariants), setting `sources.discover_status = 'done'` in the **same transaction** as every accepted card for that revision. An already committed revision is a no-op; an older revision cannot mark a newer revision done or failed. Each output of a source gets an independent `discovery_results` mapping. On delayed attachment retry, route an identical output to its current owner, even after flat absorption or explicit evidence split. An output with a retired owner is not recreated. Material updates to an existing matched offer annotate in place (date + before/after values) without bumping `published_at`.

---

## 4. Match

Matching runs on demand when plausible candidates exist, using a **dedup/attribution recall funnel decoupled from user text search** (so paraphrased titles such as `"招行十元风暴满5000"` vs. `"招商银行年末消费满5000抽奖"` are never missed by keyword lookup):

1. **Stage 1 — Deterministic `entity_keys` pool (`IssuerRegistry` + `HardCandidateFilter`):**
   - Extract all normalized bank, payment-platform, and major co-brand merchant keys into `entity_keys_json` (e.g. `["bob", "sinopec"]`) so co-brand offers intersect regardless of which partner leads the title.
   - Apply mode-specific hard exclusions:
     - **`offerDedup` mode:** Intersecting `entity_keys`, overlapping campaign period (or recent 60 days), eliminating explicit debit vs. credit conflicts (when both sides state card type), incompatible regional branches (when stated), and explicit user splits (`split_from_ids_json`, `split_from_source_ids_json`).
     - **`factAttribution` mode:** Intersecting `entity_keys`, widened to recent 120 days (covering cross-month delayed payouts such as January vouchers for a December campaign), eliminating explicit card-type conflicts and user splits.
2. **Stage 2 — Small-pool full pass / Large-pool 5-signal Top-8:**
   - When the Stage 1 pool has **≤ 8 candidates** (~90% of single-issuer pools in a personal library), send **all candidates** directly to `MatchCodec` (100% recall).
   - When > 8 candidates exist, rank by 5 independent signals and take Top 8: exact normalized URL/passphrase (+100), shared numeric fingerprints (`5000`, `200`, `25`, `5%`, +25), same `category` (+15), `NLTokenizer` + CJK 2-gram overlap (+0–30), and deadline/publication proximity (+10).
3. **Stage 3 — Strict enum selection (`MatchCodec`):** Present one target item with supporting evidence and labeled candidate summaries (`A`, `B`, ...), requiring an explicit per-request enum with `"NONE"` abstention (`thinking: off`, `strict json_schema`):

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

4. **Host enforcement (flat evidence absorption):** Reject unknown labels or incompatible scopes. Discovery plans and explicit `OfferRepository.mergeOffers` operations share flat absorption logic—evaluating official-vs-community source precedence before evidence union, reconciling non-conflicting user metadata (`is_favorite`, per-offer dismissal, `user_notes`, `user_field_ts_json`), absorbing source-tagged `evidence_json`, `entries_json`, and `attachments_json`, promoting richer non-user-locked fields, and removing the absorbed duplicate (no `canonical_offer_id` parent chains; Target behavior ensures dismissed offers never resurface). When a personal fact receipt matches multiple plausible offers, multiple plausible periods (e.g., cross-month notice without stated period), or multiple bank allowance pools ambiguously, keep mutations uncommitted and record a `PendingFactItem` in `receipt_facts` for one-tap confirmation in Mac's Pending Actions popover.

---

## 5. Extract & LinkSafety

### 5.1 Unified Fact Lane (`FactGate` → 18-Field `FactRead`)

Both live incoming messages and historical backfill pass through one unified Fact lane:

1. **High-recall `FactGate` (`thinking: off`, `{"hasFact": true | false}`):** Fast boolean gate (~178–400 ms/msg) tuned toward **100% recall** (19/19 P0 recall baseline, tolerating modest false escalations into `FactRead` rather than missing real receipts), keeping non-fact SMS bursts (OTPs, delivery notices, marketing) from stalling inference with serial `b512` calls.
2. **`FactRead` (`thinking_budget: 512`, automatic fallback to `off + strict json_schema`):** Emits a **18-field** typed JSON array separating required `issuer` from nullable `campaignName` so `EvidenceGuard` can deterministically gate campaign-bound updates:

```json
{
  "type": "array",
  "items": {
    "type": "object",
    "properties": {
      "src":            {"type": "string"},
      "category":       {"type": "string", "enum": ["enrollment", "achievement", "progress", "award_promised", "claim_unlocked", "award_delivered", "usage", "balance_checkpoint", "community_report"]},
      "polarity":       {"type": "string", "enum": ["confirmed", "negated_or_failed", "expected_future", "attributed_other"]},
      "issuer":         {"type": "string"},
      "campaignName":   {"type": ["string", "null"]},
      "summary":        {"type": "string"},
      "quantity":       {"type": ["integer", "null"]},
      "amount":         {"type": ["number", "null"]},
      "unit":           {"type": ["string", "null"], "enum": ["cny", "usd", "hkd", "count", "points", "miles", "percent", null]},
      "progressKind":   {"type": ["string", "null"], "enum": ["total", "delta", "remaining_gap", "achieved", null]},
      "cutoffDate":     {"type": ["string", "null"]},
      "credentialCode": {"type": ["string", "null"]},
      "expiresAt":      {"type": ["string", "null"]},
      "period":         {"type": ["string", "null"]},
      "cardLast4":      {"type": ["string", "null"]},
      "rewardKind":     {"type": ["string", "null"], "enum": ["voucher", "cash_credit", null]},
      "payoutDeadline": {"type": ["string", "null"]},
      "evidenceQuote":  {"type": ["string", "null"]}
    },
    "required": ["src", "category", "polarity", "issuer", "campaignName", "summary", "quantity", "amount", "unit", "progressKind", "cutoffDate", "credentialCode", "expiresAt", "period", "cardLast4", "rewardKind", "payoutDeadline", "evidenceQuote"],
    "additionalProperties": false
  }
}
```

- **Evidence and commit:** The prompt and validator share `B1` for unsegmented nonblank text. Quotes, public posts and community claims cannot establish personal receipt facts. A match is only a proposal. `NONE` never selects an offer, even when there is a single candidate. Keep a confirmed unnamed grant independent of the candidate pool. Recheck scoped targets and commit the whole fact lane atomically, including source-local replay decisions. Interpret implicit progress and reward kinds from the anchored source before generating a stable identity. Replaying an explicit version of the same interpretation must not add a second ledger entry. Use `evidenceQuote` for the verbatim action clause, not for generated commentary. Verify the excerpt against its source before using the location. Use independently evidenced actions, not a verb count or separator count. One clause can assign progress to two explicit months; a numbered unit can carry its own expiry. A usage and a balance in the same receipt are different observations, not two debits. A later code list does not identify which anonymous voucher was used. Preserve adjacent qualifiers such as the payout type or an estimate; an unrelated advertisement cannot identify a debited service. Do not use summary text, model order, or target offer as identity. Keep the decision and result references in `receipt_facts` on Mac. These contract changes require a separate live-model evaluation.
- **Auto-tracking, polarity & deterministic sign rules:**
  - **Campaign facts (`enrollment`, `progress`, `achievement`):** Applied automatically only when `campaignName != nil` and `polarity == .confirmed`. Vague spending nudges or unattributed spend notices (`campaignName == nil`), negated notices (`negated_or_failed`), and future projections (`expected_future`) are deterministically rejected from confirming enrollment or setting `isAchieved`. `ProgressSnapshot.progressKind` preserves `total` vs. `delta` vs. `remaining_gap` vs. `achieved` so incremental updates (`+500`) never render as cumulative totals (`500`). When a confirmed explicit enrollment receipt arrives before any public offer exists, the host creates a minimal stub offer/participation (enabling tracking with reminders OFF) so rules can backfill later. Cross-month receipts with an unstated period route to `receipt_facts` rather than defaulting blindly to the receipt month.
  - **Wallet facts (`claim_unlocked`, `award_delivered`, `award_promised`):** Recorded into `entitlements` with deterministic `origin_key` idempotency. `award_delivered` links back to its originating period/`claimable` right so fulfilled claim actions close cleanly; cashback/rebate settlements record historical payout results without spawning usable vouchers; `award_promised` populates `expected_payout_deadline` only when an explicit official latest payout date is stated—never an estimate—to drive bounded D+1/D+8 overdue checks. `rewardKind: cash_credit` represents a non-spendable settlement. Keep `payoutDeadline` separate from expiry and estimates. A campaign and period can be identified before enrollment; record the reward with its personal owner without fabricating a signup. Reconcile a reported quantity with later individual codes rather than appending a second batch.
  - **Entitlement usage & balance (`usage`, `balance_checkpoint`):** Explicit service debit (`已核销 1 次`) and remaining-count (`剩余 5 次`) SMS append to `entitlements.logs_json` with deterministic `originKey` **only when a single bank allowance pool matches uniquely**; when the same institution holds multiple plausible pools (e.g., lounge + airport transfer), route to `receipt_facts` for confirmation. **Swift never trusts the LLM's arithmetic sign:** `EvidenceGuard` takes `abs(amount)` and enforces sign strictly by `category` (`usage` → `-abs`, `grant`/`award_delivered` → `+abs`, `balance_checkpoint` → absolute balance). `BalanceCalculator` applies signed addition and lets a `balance_checkpoint` supersede any `usage` entry from the same `sourceId`. **Airline mileage SMS are excluded** (Mac official API refresh is the sole automatic source).
  - **Community feedback (`community_report`, `attributed_other`):** Only on an explicit match, appended verbatim (bounded to 2 KB) to `offers.evidence_json` with speaker and timestamp in real time (A4), kept strictly separate from official terms and personal facts.
- **Deterministic `cutoffDate` safety:** Prompts separate past data-as-of dates (`cutoffDate`) from future deadlines (`expiresAt`); `EvidenceGuard` clamps any `cutoffDate > source.receivedAt` to `nil`.

| Input Pattern | Discover Lane | Fact Lane (`FactGate` → `FactRead`) |
|---|---|---|
| Enrollment confirmation + Friday fuel promo | Emit fuel promo card | Bind receipt independently (`enrollment`, `confirmed`, `campaignName != nil`; creates stub if offer absent) |
| Explicit official campaign progress / remaining gap / achievement | `[]` | Append `ProgressSnapshot` preserving `progressKind` (`total`/`delta`/`remaining_gap`/`achieved`); reject `expected_future` from `isAchieved` |
| Generic spend nudge (`campaignName: null`) / ordinary spend / refund / bill / OTP / reservation | Independent promo only (if any) | `[]` (dropped by `EvidenceGuard`) |
| Two vouchers granted (`quantity: 2` or distinct `credentialCode`s) | `[]` | Commit 2 independent `entitlements` rows with deterministic `origin_key` & `expiresAt`; close linked `claimable` task if fulfilling one |
| Cashback/rebate payout notice (`award_delivered`) | `[]` | Record settled historical payout result tied to period/participation; do not spawn a usable voucher |
| Official lounge debit ("已核销1次，剩余5次") | `[]` | Append `usage` (host-forced `-1`) + `balance_checkpoint` (`5`) on unique pool match (same-source checkpoint sets balance to `5`); route to `receipt_facts` if bank has ≥ 2 plausible pools |
| Airline flight mileage credit / balance SMS | `[]` | Ignored by `EvidenceGuard` (Mac airline API refresh is sole source) |
| Group member reports payout or pitfall | `[]` (unless independent single-sender offer) | Append `community_report` (`attributed_other`) to raw evidence timeline |

### 5.2 Purpose-Specific Extraction Contracts

| Consumer | Trigger | Extracted Fields | Host Responsibility (`DealRadarCore`) |
|---|---|---|---|
| **Fit** | Automatic on active offers | Flat **DNF** `FitPredicate` (OR of single-card AND clauses over bank, cardType, tier, network, region, invited + explicit exclusions & unmodeled flag) | Evaluate Kleene 3-valued logic against `holdings` (Target: structured `FitEvaluation` returning `适用`/`待定`/`不适用`, matched `holdingIds`, and primary reason; separating card-issuing region from user region) |
| **Planning** | **On-demand when user opts into reminders or edits a tracked schedule on Mac** (decoupled from instant one-tap Track) | Editable suggestions for `enrollmentMode`, `enrollmentDeadline` (preserving date-only vs. timed precision), timezone, `validWeekdays`, `periodQuota`, `DropSchedule`, `paymentChannel`, `tiers` | Pre-fill the Mac reminder/schedule editor for confirmation; never block one-tap Track, never auto-enable reminders, and never fabricate missing `weekdays`, `dayOfMonth`, or cutoff clock hours |
| **Progress / Wallet** | Automatic via 18-field `FactRead` | `issuer`, `campaignName`, `amount`, `unit`, `progressKind`, `cutoffDate`, `credentialCode`, `expiresAt`, `period`, `cardLast4`, `rewardKind`, `payoutDeadline`, `evidenceQuote` | Convert via `Decimal` → uniform `scale = 2` `ScaledQuantity`; enforce `campaignName != nil`, unique offer/period/pool, `polarity == .confirmed`, category-driven sign, `originKey` idempotency & future-cutoff clamp; update embedded `logs_json` |
| **Visual Poster (`QR#`)** | Automatic on poster attachments | Per Vision square barcode region (`QR1`..`QRn`): `purpose`, `ownerOffer` (or `"NONE"`), `isPrimaryAction` | Decode literal QR URLs via Vision, deduplicate text+QR URLs via `EntryNormalizer`, block non-action/ambiguous codes, retain full-resolution original poster & sync `attachments_json` |
| **LinkSafety** | Automatic before OpenGraph fetch on non-action URLs that passed Swift token/SSRF guard (A9.2) | `isOneTimeOrPersonal: Bool` | Skip OpenGraph network fetch and fall back to raw link whenever either Swift's deterministic personal-token/SSRF guard OR `LinkSafetyCodec` flags the URL (or decoding fails) |

### 5.3 Visual Poster (`QR#`) Attribution Schema

Discovery receives the actual image even when no QR exists, including materialized late attachments. Discovery and QR attribution share one in-memory PNG conversion per material. Initial capture, attachment retry and fallback detection use the same source-local QR numbering and deduplication. Only the uniquely attributed card gets its action entry. Conflicting or nonexistent anchors cannot grant that action. Missing image material or an attribution naming an undiscovered offer must not be recorded as successful empty discovery.

Native macOS Vision detects all square QR code bounding boxes via `VNDetectBarcodesRequest` before VLM inference (literal decoded payloads are withheld from the VLM so attribution relies strictly on visual captions and layout). Full-resolution original posters are always retained in `AttachmentStore` and linked via `offers.attachments_json`.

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

### 5.4 External Link Safety Gate (`LinkSafetyCodec`)

Automatic OpenGraph link metadata previews are retained in v1 (A9.2) strictly behind **two mandatory pre-fetch checks** before `LinkMetadataAdapter` issues any network request:

1. **Deterministic Swift personal-token & SSRF guard (runs first, zero network):** Immediately rejects loopback/private IPs, embedded `@` userinfo, `wx-db` official-account redirects, action URLs, and URLs carrying personal/session/tracking tokens (`token`, `access_token`, `auth`, `ticket`, `code`, `openid`, `unionid`, `uid`, `user_id`, `phone`, `mobile`, `sig`, `sign`, `signature`, `session`, `sid`, `key`, `secret`, `invite`, `share_id`, or high-entropy opaque query values ≥ 24 chars).
2. **Local AI one-time-link classification (`thinking: off`, `strict json_schema`):** Evaluates the surviving URL together with its surrounding message text:

```json
{
  "type": "object",
  "properties": {
    "isOneTimeOrPersonal": {"type": "boolean"}
  },
  "required": ["isOneTimeOrPersonal"],
  "additionalProperties": false
}
```

Only URLs returning `{"isOneTimeOrPersonal": false}` proceed to OpenGraph preview fetching; any `true` result or decode failure fails closed (skips network fetch and preserves the raw link untouched).

---

## 6. On-Demand Summarize (`SummarizeCodec`)

Offer detail views explain structured rules first, collapse original official text until requested (G5), keep official evidence, community reports, and `user_notes` separate, and allow clicking a field to locate its originating passage inline within detail (no standalone trailing Evidence Inspector).

- **Explicit trigger only:** When an offer accumulates multiple rule excerpts or community tips, tapping **"AI Summarize"** on Mac runs `SummarizeCodec` (prose lane, no `strict json_schema`) over the raw evidence list and stores the optional read-only output in `offers.ai_summary_markdown`.
- **Safety boundary:** Never modifies `user_notes`, Pass 1 fields, schedules, enrollments, or balances; preserves official vs. community attribution; disallows raw HTML and unsafe URL schemes (`file://`, `javascript:`) during rendering.

---

## 7. Execution Policy

- **Steady-state local model:** Ongoing live Mac inference runs on one externally managed resident **`Qwen3.5-4B-8bit`** instance (~6.5 GB RSS) served by local oMLX (`127.0.0.1`). `OMLXClient` checks `/v1/models` to verify the expected model ID is loaded; when oMLX is unavailable, sources continue capturing into `sources(pending)` without error and the Operations Center / menu bar surfaces a clear status notice.
- **Optional one-time initial backfill fast API:** Because the initial full history scan covers all available authorized history without a fixed lookback, `OMLXClient` supports an optional temporary remote OpenAI-compatible HTTP endpoint (`baseURL`, Keychain `apiKey`, `model`, concurrency `4–16`) used exclusively for the one-time full backfill. It executes the exact same prompts, schemas, and `EvidenceGuard` checks, and automatically hands off to local oMLX once initial backfill finishes.
- **Thinking-depth lanes:**
  - **Fast lane (`thinking: off` + `strict json_schema`, `temperature: 0`):** `Discover`, unified high-recall `FactGate`, `Match`, `LinkSafety`, `VisualPoster` (`QR#`), and `Extract(Fit)` (flat DNF).
  - **High-stakes lane (`thinking_budget: 512`, omitting `response_format` so oMLX keeps `<think>` active):** 18-field `FactRead` and user-triggered `Extract(Planning)`. `OMLXClient` strips `<think>...</think>` blocks and markdown code fences before JSON decoding, and automatically retries via `off + strict json_schema` on decode failure.
  - **Prose lane:** User-triggered `SummarizeCodec` Markdown summary without `strict json_schema`.
- **`InferenceQueue`:** Simple `actor` queue with fixed concurrency **2** on local oMLX (or configurable concurrency `4–16` during the one-time fast backfill API run). Live incoming items and interactive Mac actions ("AI Summarize", opt-in schedule pre-fill, and targeted reanalysis) jump ahead of historical backfill (skipping `Fit` extraction for already-expired offers). Transient HTTP errors retry briefly (1–2×) and leave `sources` rows `pending` to resume naturally on wake or restart. Inference never runs inside a GRDB write transaction.
- **Single-item & date-range batch reanalysis (D3, target UI):** Users can trigger reanalysis on a single source/offer or across a selected date range (e.g., after prompt, rule, or model updates). Reanalysis re-runs the same codecs over immutable `sources` rows, previews the actual projected offer changes (`OfferRepository.previewDiscovery`, sharing owner resolution and absorption rules with commit), requires user confirmation before applying overwrites, and strictly respects `user_field_ts_json` field locks, explicit splits (`split_from_ids_json`, `split_from_source_ids_json`), deterministic `originKey` idempotency, and fixed `published_at`.
- **Operations vs. offline debugging (A10):** Production Mac UI exposes operational task status, pause/resume/cancel, retries, error localization, and necessary operational logs in the Mac Operations Center—never an in-app per-inference raw prompt/output inspector. Prompt/model evaluation runs strictly offline via `scripts/eval_ai_pipeline_4b.py` and private evaluation archives kept outside Git.

---

## 8. Verification & Empirical 4B Baseline

All AI codecs are verified offline against deterministic fixtures in `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py` before wiring into production writes, alongside the [build plan verification](ARCHITECTURE.md#7-focused-v1-ui-binding--implementation-plan) and [product regression gates](product/Acceptance.md#regression-gates).

### Required Counterexample Coverage

| Capability | Core Checks & Counterexamples |
|---|---|
| **Discover** | Mixed receipt + promo SMS; two tasks sharing one monthly cap; tiered single purchase; concrete `card_apply` gift vs. vague annual-fee upgrade & paid installment rate discount; cross-sender group trap (must not splice across participants); 5-section official article without emitting header/footer as offers; date-only deadlines without fabricated cutoff hours. |
| **Match** | 3-way candidate reorder stability; co-brand bank-vs-merchant `entity_keys` recall; paraphrased title + shared numeric fingerprint recall; delayed Jan payout for Dec while Jan campaign is active; ambiguous two-campaign payout or cross-month period (routed to `receipt_facts`); debit vs. credit; region mismatch; user-protected split; merged offer preserving user flags & official precedence. |
| **FactGate & 18-Field FactRead** | Explicit `issuer` + `campaignName` split (vague bank-only notice yields `campaignName: null`); negated enrollment/achievement and `expected_future` never setting `isAchieved`; promised future grant (official deadline vs. estimate) vs. actual receipt; `remaining_gap` vs. `delta` vs. `total`; reservation vs. usage; ambiguous multi-pool bank debit routed to `receipt_facts`; WeChat group forwarded bank SMS blocked from personal mutation; distinct `credentialCode` pair & cashback non-voucher settlement; `expiresAt` vs. `cutoffDate` separation; `cardLast4`; unified high-recall gate (19/19 P0 recall); Swift sign normalization when LLM outputs positive `usage` amount. |
| **Visual Poster (`QR#`)** | Follow/support/referral/app-download code traps; reversed layout order; ambiguous bare code between two offers; multi-tier single offer. |
| **LinkSafety** | Personal-token URLs (`?token=`, `?openid=`, `?uid=`, `?sig=`, high-entropy short tokens) blocked deterministically before AI; one-time claim/coupon/unsubscribe links rejected by `LinkSafetyCodec`; clean public campaign info URLs allowed for OpenGraph preview; decode/network failures fall back cleanly to raw link. |

### Recorded `Qwen3.5-4B-8bit` Baseline (`EvalFixtures/ai_pipeline/`)

| Suite | Mode | Observed Result | Latency / Concurrency |
|---|---|---|---|
| **Discover (35 P0 cases)** | Pure `off` + strict 8-field schema (ZH) | **35/35 exact count** (14/14 recall, 0/21 FP, 0 parse errors) | 28.7 s total (`@4x`) |
| **FactGate (35 P0 + 120 noise)** | Pure `off` + `{"hasFact": bool}` (ZH, recall-first) | **19/19 P0 recall (100%)**, **0/16 P0 neg FP**, **0/120 noise FP** (83% KV cache) | 7.5 s P0 (`@4x`), ~178 ms/msg (`@8x`) |
| **FactRead (historical 35 P0, 15 fields; not a 18-field evaluation)** | `b512` + `off` fallback | **21/22 recall (95.5%)**, **0 safety violations**, exact `amount/unit/progressKind/credentialCode/expiresAt/cardLast4` | Concurrency 2 |
| **Match (36 reorder trials)** | `off` + strict `"NONE"` enum (ZH) | **21/21 positive**, **11/15 abstention** (4 residual links eliminated by `HardCandidateFilter`) | 5× faster than `b256` |
| **Extract(Fit) (20 DNF cases)** | Pure `off` + strict flat-DNF schema (ZH) + Kleene 3-valued eval | **20/20 exact**, **0 false kills (`适用`→`不适用`)**, **0 false accepts**, **0 parse errors** | 21.0 s total (`@4x`) |
| **LinkSafety (24 cases)** | Stage-1 deterministic token/SSRF/wx-db guard + Stage-2 `off` `{"isOneTimeOrPersonal": bool}` (ZH) | **24/24 exact** (**8/8** det blocks, **9/9** AI one-time/personal blocks, **7/7** safe allows), **0 unsafe leaks**, **0 false blocks** | 4.4 s total (`@4x`, P50 919 ms) |
| **SMS Noise Discover (120 msgs)** | Pure `Discover(off)` | **0/120 false positives** (84% KV cache) | ~171–422 ms/msg (`@8x`) |
| **Visual QR Posters (8 posters, 11 QRs)** | Native Vision `QR#` + VLM (`off`, URL hints hidden) | **8/8 offer counts**, **11/11 purpose & primary-action accuracy**, **0 wrong primary actions** | 22.7 s (`@2x`) |
