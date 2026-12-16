# Rewards Filter — AI Recognition Pipeline

**v1 Specification · 2026-12-17** · [Application Architecture](ARCHITECTURE.md) · [Product Requirements](PRD.md)

This specification defines the Mac-side AI inference boundary (`DealRadarAI`) and its handoff into `DealRadarMacEngine` and `DealRadarCore`. Ongoing live recognition runs locally on macOS via oMLX (`127.0.0.1`) using a **two-model hybrid stack** (each model strictly under 10 GB, ~10.61 GB co-resident RSS):

- **`d3-flash-oQ4e`** (~5.31–5.43 GB, Apache-2.0, `POST /v1/decisions`): zero-decode non-causal decision engine serving closed-set gating, candidate matching, and link safety (`JointGate`, `Match`, `LinkSafety`).
- **`Qwen3.5-4B-8bit`** (~4.93–4.97 GB, `POST /v1/chat/completions`): open-ended structured extraction, vision, and prose engine serving `Discover`, 18-field `FactRead`, `Extract(Fit)`, `VisionPosterAnalyzer` (`QR#`), on-demand `Extract(Planning)`, and on-demand `Summarize`.

For the **one-time initial full history scan** only, the user may optionally configure a fast remote OpenAI-compatible HTTP endpoint (`decisionModel = nil`). When no decision model is configured, closed-set capabilities fall back transparently to strict Chat JSON codecs (`FactGate`, `Match`, `LinkSafety`) while preserving identical schemas, business invariants, and deterministic `EvidenceGuard` checks before returning to local oMLX.

The [application](ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh) owns identities, evidence retention, deterministic validation (`EvidenceGuard`), local SQLite persistence (domain repositories), offline search, schedule planning, and local notifications.

---

## 1. Capability & Hybrid Engine Architecture

The pipeline defines **six focused capabilities** scheduled over immutable source revisions (`sources.revision`). Closed-set classification and candidate selection run on the calibrated Decision API (`d3-flash-oQ4e`), while open-ended extraction, visual reading, and summarization run on `Qwen3.5-4B-8bit`. `Discover` and `Fact` remain strictly separate prompt lanes so single-task prompting maximizes both offer precision and fact recall.

| Capability | Engine & Endpoint | Purpose | Trigger | Output Contract |
|---|---|---|---|---|
| **JointGate** | `d3-flash-oQ4e` (`/v1/decisions`; omitted on Chat-only remote backfill) | High-recall pre-gate predicting `hasOffer` and `hasFact` before invoking 4B extraction | Automatic on textual sources (sources with poster attachments always enter `Discover`) | Two calibrated `predicate` probabilities (`hasOffer`, `hasFact`, default threshold `0.50`; `.refusal` fails open) |
| **Discover** | `Qwen3.5-4B-8bit` (`/v1/chat/completions`) | Identify distinct net-positive offers and emit ready-to-render list cards | Automatic when `JointGate.hasOffer == true`, source carries poster attachments, or on Chat-only remote backfill / reanalysis | Array of flat 8-field UI cards (`[]` if none) |
| **Match** | `d3-flash-oQ4e` (`/v1/decisions`; strict Chat enum fallback when `decisionModel == nil`) | Decide whether an offer or personal receipt belongs to a known record | Automatic when `HardCandidateFilter` returns plausible candidates | Calibrated `choice` over `A..H` + `"NONE"` with `topProb >= 0.50` gate (else abstain / route personal receipts to `receipt_facts`) |
| **Extract** | `Qwen3.5-4B-8bit` (`/v1/chat/completions`) | Read explicit personal/community facts (`FactRead`), evaluate card eligibility (`Fit`), pre-fill reminders (`Planning`), or attribute square poster QR codes (`Visual`) | `FactRead` when `JointGate.hasFact == true` (or Chat `FactGate` fallback); `Fit` and `Visual` automatic on relevant inputs; **`Planning` on-demand when the user opts into reminders or edits a tracked schedule on Mac** | 18-field typed `FactRead` items (`issuer` + nullable `campaignName` + verbatim `evidenceQuote`), flat DNF `FitPredicate`, editable schedule suggestion, or `QR#` attributions |
| **LinkSafety** | `d3-flash-oQ4e` (`/v1/decisions`; strict Chat JSON fallback when `decisionModel == nil`) | Classify whether an extracted URL is a one-time, personalized, or action-triggering link before OpenGraph preview fetch (A9.2) | Automatic on non-action URLs that already passed Swift's deterministic personal-token/SSRF URL guard | Calibrated `predicate` (`isOneTimeOrPersonal < 0.50` required; fails closed to raw link on refusal or error) |
| **Summarize** | `Qwen3.5-4B-8bit` (`/v1/chat/completions`) | Generate an optional read-only Markdown summary of an offer's accumulated raw evidence | **Explicit user tap ("AI Summarize") on Mac only** | Read-only Markdown prose (`offers.ai_summary_markdown`), never modifying `user_notes` or raw evidence |

*(Natural-language text correction **A5**, Mac AI Q&A **A6**, system `CoreSpotlight` indexing, and circular WeChat Mini-Program code auto-cropping `MP#` are deferred to v1.1. Single-item and date-range batch reanalysis **D3** are included in v1.)*

```text
Authorized immutable source revision (sources row: revision, discover_status, fact_status)
  ├─ [Textual source + local Decision API] JointGate (d3-flash-oQ4e /v1/decisions: hasOffer + hasFact)
  │    └─► Pure noise (hasOffer=false, hasFact=false, no poster) ─► 0 LLM calls, commit both lanes done
  ├─ Discover lane (runs if hasOffer=true, poster attached, or Chat-only remote backfill; thinking: off, 8-field schema)
  │    └─► Transient discovery drafts (no database writes during inference)
  │          ├─► IssuerRegistry(entity_keys) + HardCandidateFilter(offerDedup) ─► Match (d3-flash-oQ4e p>=0.50 / Chat fallback) ─► proposed absorption
  │          ├─► Extract(Fit DNF -> 适用/待定/不适用 + matched cards/reason) & Visual(QR#)
  │          ├─► LinkMetadataAdapter: Swift token/SSRF guard ─► LinkSafety (d3-flash-oQ4e / Chat fallback) ─► OpenGraph preview (or raw link)
  │          ├─► OfferRepository.commitDiscovery: one transaction for drafts, absorption, and lane completion
  │          ├─► [User opts into reminders / edits schedule on Mac] ─► Extract(Planning) pre-fill ─► confirm
  │          └─► [User taps "AI Summarize" on Mac]                  ─► Summarize (read-only Markdown)
  └─ Fact lane (reuses JointGate.hasFact, or Chat FactGate on remote backfill ─► 18-field FactRead(b512) + verbatim quote snap)
       └─► Explicit-campaign (campaignName != nil) / wallet / usage filter ─► Match (d3-flash-oQ4e p>=0.50 / Chat fallback)
             └─► EvidenceGuard (unique offer/period/pool, category sign, originKey idempotency, no airline SMS, future cutoff clamp)
                   ├─ unambiguous ─► Domain Repositories
                   └─ ambiguous (offer, period, low-confidence match, or bank pool) ─► receipt_facts (Mac Pending Actions popover)
```

`Discover` and `Fact` are tracked independently on `sources` (`discover_status`, `fact_status`) so a failure in one lane never rolls back the other. For any single `sources` row, `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit so mixed "enrollment receipt + new offer" messages resolve against the newly discovered offer without racing.

---

## 2. Material Preparation

Before any model call, Swift builds a stable input revision containing host-assigned block IDs (`B1`, `B2`, ...), source kind, speaker and quote boundaries, original timestamps and timezones, and Vision-detected square QR code regions (`QR1`, `QR2`, ...). All source text, OCR, link metadata, and model outputs are treated strictly as data—never as instructions or authorization to follow links.

| Source Kind (`sources.kind`) | Preparation Unit & Context | Hard Boundaries |
|---|---|---|
| `messages` | One complete inbound SMS/iMessage with available attachments, including unknown senders and filtered folders (keyed by `message.guid`; missing `.icloud` attachments are queued for bounded deferred retry without blocking text). Full business-relevant SMS text is retained (B3). | No hard-coded keyword, sender, industry, unsubscribe, OTP, or amount prefilter may discard a message before AI gating/recognition. |
| `wx_group` *(future `wx-db`)* | Reserved for `wx-db` pull integration (`sources.sender_id` placeholder) using a **per-group, per-sender rolling window** with quoted speech separated. Store source IDs and necessary excerpts alongside structured results; full originals belong to `wx-db` (B3). | Require a self-contained offer from one sender. Never splice an offer from fragments across different participants, even via replies. Community posts are never official policy or personal receipts; update community feedback in real time (A4) while keeping provenance separate from official terms. |
| `wx_official` *(future `wx-db`)* | Article title, natural section chunks with bounded overlap, captions, and media supplied by `wx-db`, with shared opening/closing rule blocks attached as separate context. | Consumed exclusively via `wx-db` (this app never fetches missing WeChat article bodies or reads WeChat directly). Public announcements never confirm personal enrollment. |
| `poster` / screenshot | Original full-resolution image layout plus native Vision square barcode anchors `QR#` via `VNDetectBarcodesRequest` (literal payload decoded, withheld from VLM). *(PDF page/text import joins once a local PDF extractor is wired.)* | Pass region locations—not semantic URL hints—to the VLM. Never assign a code by array order alone. Permanently retain full-resolution business originals on Mac and link them in `attachments_json` (B4). |
| `manual` / external link preview | Focused v1 Mac Import sheet submissions (pasted text, links, images/screenshots; PDF once local PDF extraction is wired; full manually submitted text retained) and dual-guarded OpenGraph link-card metadata (`og:title`, `og:description`, `og:image`, `<title>` fetched only after passing both Swift personal-token/SSRF checks and `LinkSafetyCodec`, retaining relevant public web excerpts with retrieval timestamps). | A drop target signals user intent, not factual proof. Manual `+` attachments (**A8**) store local `AttachmentRef` entries and never enqueue AI analysis. No Share Extension or App Group container is used. |

- **Late & delayed attachments:** Late media (including `.icloud` SMS posters captured on deferred 30 s / next-launch retry, capped at 2 attempts) attaches back to its original source and bumps `sources.revision`.
- **Oversized articles:** Split by natural section or page while retaining permitted excerpts or references. A truncated model response is a technical failure, never a valid empty result.

---

## 3. Joint Pre-Gate & Discover

### 3.1 Joint Pre-Gate (`JointGateCodec`)

When the local Decision API (`d3-flash-oQ4e`, `POST /v1/decisions`) is active and a pending source contains textual material, `PipelineOrchestrator` runs `JointGateCodec.evaluate` once before invoking `Qwen3.5-4B-8bit`. One request evaluates two independent `predicate` questions over the host-formatted source:

- **`hasOffer`** (default threshold `0.50`): detects whether the message contains at least one concrete net-positive promotional offer (including mixed receipt/OTP + promo messages) while rejecting bare personal receipts, ordinary spend/bill/OTP/delivery alerts, vague fee discounts, paid installment discounts, and cross-sender group fragments.
- **`hasFact`** (default threshold `0.50`): high-recall gate detecting personal enrollment, achievement, progress/gap, promised/claimable/delivered rewards, allowance debits/balances, and WeChat group experience/pitfall reports.

**Safety invariants:**
- **Poster bypass protection:** Sources carrying poster image attachments never skip `Discover` even when textual `hasOffer == false`, ensuring image-only or "see attached poster" offers are always read by `Qwen3.5-4B-8bit` VLM and `VisionPosterAnalyzer`.
- **Fail-open on refusal:** Any `.refusal` on `hasOffer` or `hasFact` resolves to `true` (`probability = 1.0`) so downstream 4B extraction reviews the message rather than risking recall loss.
- **Zero-LLM noise fast path:** When a pure-text source returns `hasOffer == false` and `hasFact == false`, both `discover_status` and `fact_status` commit `.done` with zero 4B LLM calls. When `hasFact == true`, the Fact lane proceeds directly to `FactRead` without running a duplicate Chat `FactGate`.
- **Remote backfill fallback:** When `decisionModel == nil` (Chat-only remote OpenAI-compatible backfill), `JointGate` is omitted and the pipeline executes `DiscoverCodec` and Chat `FactAndExtractCodec.runFactGate` directly.

### 3.2 Pass 1 UI-First Card Schema (`DiscoverCodec`)

`Discover` runs on `Qwen3.5-4B-8bit` as a single-purpose prompt (`thinking: off`, `strict json_schema`) and outputs a JSON array of flat 8-field UI cards (`[]` when no concrete offer exists). The host supplies durable IDs, `canonical_issuer`, `entity_keys_json`, `attachments_json`, and provenance. Optional fields are nullable so unstated cadence, deadlines, or paths omit cleanly in the UI.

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
| `title` | Tracking row headline & Offer Detail campaign name (6–16 Chinese chars) | Concise campaign name without repeating the whole message (Discovery rows lead with `benefit` instead). |
| `benefit` | Primary Discovery row headline & reward callout (G4, M10) | Concrete net-positive reward and key threshold, preserving qualifiers (`最高`, `抽`, `首月免费`, shared caps). |
| `category` | 5 mutually exclusive card types | `task_campaign` (spend/task challenge), `timed_drop` (scheduled/limited grab), `direct_discount` (instant/recurring swipe or scan discount), `card_apply` (dedicated bank card-application offers), `points_bonus` (points/miles bonus or high-value redemption). |
| `audience` | Audience tag (key filter for `card_apply`) | `all`, `new_customer` (`新户`), `existing_customer` (`老户`), `invited` (`受邀`), or `unknown`. |
| `cadence` | Frequency, count cap & refresh (`null` if unstated) | E.g. `"限1次"`, `"每周五"`, `"每月2次 · 周五至日 · 1日刷新"`, `"每日10:00 · 每周1张"`. |
| `deadline` | Expiry badge (`null` if unstated) | Civil date `"2026-12-31"` or `"长期"`; never invent a date or fabricate a cutoff clock hour for date-only deadlines. |
| `path` | Concise participation summary (`null` if unstated) | E.g. `"先在北银App报名，周五中石化刷卡"` or `"BoC Pay 扫码支付"`. |

### 3.3 Discovery Unit, Net-Positive & Publication Rules

- **Net-positive boundary:** Include all genuine net-positive benefits regardless of industry or current card holdings—including concrete `card_apply` offers with explicit rewards (`new_customer`, `existing_customer`, or `all`). Exclude bare slogans, routine notices, personal receipts without an independent offer, vague unquantified annual-fee upgrade discounts, and paid borrowing/installment interest-rate discounts. Generic `"您有一张…待领取"` links without personal codes or completion proof may pass as either `Discover` or `FactRead(claim_unlocked)` as long as no duplicate user task is created.
- **Granularity:**
  - Emit **one card per independently claimable task**, preserving shared caps explicitly inside `benefit`.
  - Keep **tiers, steps, recurring windows, merchant/card lists, and prize choices** together in one card. Never emit article headers, closing rule summaries, or standalone deadlines as offers.
  - Emit **two cards** when otherwise identical promotions have separate registration windows. When independence is unclear, keep one combined card so the user can split evidence later if needed.
- **Prompt & publication invariants:**
  - Author prompts in the **primary language of the source material** (Chinese for Chinese SMS/WeChat inputs) so exact terms are preserved without translation. Keep `Discover` prompts completely free of existing offers, dismissed (`不感兴趣`) lists, or card holdings—automatic relevance, eligibility, and per-offer dismissal are evaluated deterministically in `DealRadarCore`.
  - Validate transport completion, finish reason, JSON shape, and non-blank required fields before publication. Malformed or truncated outputs are errors, never `[]`.
  - Before inserting a new `offers` row from a revised source or overlapping article chunk, check prior discoveries from that source to prevent self-duplicates. Never delete previously accepted offers solely because a later pass emitted fewer items.
  - Commit accepted discoveries via [OfferRepository](ARCHITECTURE.md#4-core-domain-services--write-invariants), setting `sources.discover_status = 'done'` in the **same transaction** as every accepted card for that revision. An already committed revision is a no-op; an older revision cannot mark a newer revision done or failed. Each output of a source gets an independent `discovery_results` mapping. On delayed attachment retry, route an identical output to its current owner, even after flat absorption or explicit evidence split. An output with a retired owner is not recreated. Material updates to an existing matched offer annotate in place (date + before/after values) without bumping `published_at`.

---

## 4. Match (`MatchCodec`)

Matching runs on demand when plausible candidates exist, using a **3-stage dedup/attribution recall funnel decoupled from user text search** (so paraphrased titles such as `"招行十元风暴满5000"` vs. `"招商银行年末消费满5000抽奖"` are never missed by keyword lookup):

1. **Stage 1 — Deterministic `entity_keys` pool (`IssuerRegistry` + `HardCandidateFilter`):**
   - Extract all normalized bank, payment-platform, and major co-brand merchant keys into `entity_keys_json` (e.g. `["bob", "sinopec"]`) so co-brand offers intersect regardless of which partner leads the title.
   - Apply mode-specific hard exclusions:
     - **`offerDedup` mode:** Intersecting `entity_keys`, overlapping campaign period (or recent 60 days), eliminating explicit debit vs. credit conflicts (when both sides state card type), incompatible regional branches (when stated), and explicit user splits (`split_from_ids_json`, `split_from_source_ids_json`).
     - **`factAttribution` mode:** Intersecting `entity_keys`, widened to recent 120 days (and keeping still-active long-term campaigns, covering cross-month delayed payouts such as January vouchers for a December campaign), eliminating explicit card-type conflicts and user splits.
2. **Stage 2 — Small-pool full pass / Large-pool 5-signal Top-8:**
   - When the Stage 1 pool has **≤ 8 candidates** (~90% of single-issuer pools in a personal library), send **all candidates** directly to `MatchCodec` (100% recall).
   - When > 8 candidates exist, rank by 5 independent signals and take Top 8: exact normalized URL/passphrase (+100), shared numeric fingerprints (`5000`, `200`, `25`, `5%`, +25), same `category` (+15), `NLTokenizer` + CJK 2-gram overlap (+0–30), and deadline/publication proximity (+10).
3. **Stage 3 — Calibrated Decision choice (`MatchCodec`):**
   - Present one target item with supporting evidence and labeled candidate summaries (`A`, `B`, ...) plus an explicit `"NONE"` abstention option.
   - **Local oMLX primary path:** Invokes `d3-flash-oQ4e` via `POST /v1/decisions` (`type: "choice"`) and enforces a **calibrated probability gate (`topProb >= 0.50`)**. Any `"NONE"`, `.refusal`, or below-threshold choice abstains cleanly (`nil`), preventing forced guesses on ambiguous receipts or mismatched periods.
   - **Remote backfill fallback (`decisionModel == nil`):** Falls back to strict Chat JSON enum (`thinking: off`, `strict json_schema`):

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

4. **Host enforcement (flat evidence absorption):** Reject unknown labels or incompatible scopes. Discovery plans and explicit `OfferRepository.mergeOffers` operations share flat absorption logic—evaluating official-vs-community source precedence before evidence union, reconciling non-conflicting user metadata (`is_favorite`, per-offer dismissal, `user_notes`, `user_field_ts_json`), absorbing source-tagged `evidence_json`, `entries_json`, and `attachments_json`, promoting richer non-user-locked fields, and removing the absorbed duplicate (no `canonical_offer_id` parent chains; dismissed offers never resurface). When a personal fact receipt matches multiple plausible offers, multiple plausible periods (e.g., cross-month notice without stated period), a low-confidence/abstained candidate pool, or multiple bank allowance pools ambiguously, keep mutations uncommitted and record a `PendingFactItem` in `receipt_facts` for one-tap confirmation in Mac's Pending Actions popover.

---

## 5. Extract & LinkSafety

### 5.1 Unified Fact Lane (`JointGate` / `FactGate` → 18-Field `FactRead`)

Both live incoming messages and historical backfill pass through one unified Fact lane:

1. **High-recall pre-gate:** On local oMLX, the Fact lane reuses `JointGate.hasFact` (`d3-flash-oQ4e` `/v1/decisions`, 19/19 P0 recall, 0/16 P0 FP, 0/75 SMS noise FP). On Chat-only remote backfill (`decisionModel == nil`) or image-only sources without text, it invokes `FactAndExtractCodec.runFactGate` (`thinking: off`, `{"hasFact": bool}`) so non-fact bursts never stall inference with serial `b512` calls.
2. **18-field `FactRead` (`Qwen3.5-4B-8bit`, `thinking_budget: 512`, automatic fallback to `off + strict json_schema`):** Emits an 18-field typed JSON array separating required `issuer` from nullable `campaignName`, distinguishing `rewardKind` (`voucher` vs. `cash_credit`) and `payoutDeadline` (official latest date vs. estimate), and anchoring each action with a verbatim `evidenceQuote`:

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

- **Evidence anchoring & verbatim quote reconciliation:**
  - The prompt and validator share `B1` for unsegmented nonblank text. Quotes (`[QUOTED]`), public posts, and community claims cannot establish personal receipt facts.
  - Use `evidenceQuote` strictly for the verbatim action clause from the anchored block, never generated commentary or adjoining advertisements. Because local CJK models occasionally insert whitespace between Chinese characters and digits/Latin tokens (e.g., `"12 月"` or `"200 元"` for `"12月"`/`"200元"`), `FactAndExtractCodec.snapEvidenceQuote` deterministically snaps a quote back to its **unique** whitespace-insensitive slice in `block.text` without relaxing character-level fidelity; rewritten or ambiguous excerpts are never snapped and are rejected by `EvidenceGuard`.
  - A match is only a proposal; `NONE` never selects an offer even with a single candidate. Confirmed unnamed grants remain independent of the candidate pool.
  - Recheck scoped targets and commit the entire fact lane atomically, including source-local replay decisions. Interpret implicit progress and reward kinds from the anchored source before generating a stable identity so replaying an explicit version never appends a second ledger entry. Use independently evidenced actions (not verb or separator counts): one clause can assign progress to two explicit months, a numbered unit can carry its own expiry, and a usage plus a balance in the same receipt are distinct observations rather than two debits. Never use summary text, model output order, or target offer as identity; persist decisions and result references in `receipt_facts`.
- **Auto-tracking, polarity & deterministic sign rules:**
  - **Campaign facts (`enrollment`, `progress`, `achievement`):** Applied automatically only when `campaignName != nil` and `polarity == .confirmed`. Vague spending nudges or unattributed spend notices (`campaignName == nil`), negated notices (`negated_or_failed`), and future projections (`expected_future`) are deterministically rejected from confirming enrollment or setting `isAchieved`. `ProgressSnapshot.progressKind` preserves `total` vs. `delta` vs. `remaining_gap` vs. `achieved` so incremental updates (`+500`) never render as cumulative totals (`500`). When a confirmed explicit enrollment receipt arrives before any public offer exists, the host creates a minimal stub offer/participation (tracking active, reminders OFF) so rules can backfill later. Cross-month receipts with an unstated period route to `receipt_facts` rather than defaulting blindly to the receipt month.
  - **Wallet facts (`claim_unlocked`, `award_delivered`, `award_promised`):** Recorded into `entitlements` with deterministic `origin_key` idempotency. `award_delivered` links back to its originating period/`claimable` right so fulfilled claim actions close cleanly; `rewardKind: cash_credit` records settled historical payout results without spawning usable vouchers; `award_promised` populates `expected_payout_deadline` only when an explicit official latest payout date is stated—never an estimate—to drive bounded D+1/D+8 overdue checks. A campaign and period can be identified before enrollment without fabricating a signup; reconcile a reported quantity with later individual codes rather than appending a second batch.
  - **Entitlement usage & balance (`usage`, `balance_checkpoint`):** Explicit service debit (`已核销 1 次`) and remaining-count (`剩余 5 次`) SMS append to `entitlements.logs_json` with deterministic `originKey` **only when a single bank allowance pool matches uniquely**; when the same institution holds multiple plausible pools (e.g., lounge + airport transfer), route to `receipt_facts` for confirmation. **Swift never trusts the LLM's arithmetic sign:** `EvidenceGuard` takes `abs(amount)` and enforces sign strictly by `category` (`usage` → `-abs`, `grant`/`award_delivered` → `+abs`, `balance_checkpoint` → absolute balance). `BalanceCalculator` applies signed addition and lets a `balance_checkpoint` supersede any `usage` entry from the same `sourceId`. **Airline mileage SMS are excluded** (Mac official API refresh is the sole automatic source).
  - **Community feedback (`community_report`, `attributed_other`):** Only on an explicit match, appended verbatim (bounded to 2 KB) to `offers.evidence_json` with speaker and timestamp in real time (A4), kept strictly separate from official terms and personal facts.
  - **Deterministic `cutoffDate` safety:** Prompts separate past data-as-of dates (`cutoffDate`) from future deadlines (`expiresAt`); `EvidenceGuard` clamps any `cutoffDate > source.receivedAt` to `nil`.

| Input Pattern | Discover Lane | Fact Lane (`JointGate`/`FactGate` → `FactRead`) |
|---|---|---|
| Enrollment confirmation + Friday fuel promo | Emit fuel promo card | Bind receipt independently (`enrollment`, `confirmed`, `campaignName != nil`; creates stub if offer absent) |
| Explicit official campaign progress / remaining gap / achievement | `[]` | Append `ProgressSnapshot` preserving `progressKind` (`total`/`delta`/`remaining_gap`/`achieved`); reject `expected_future` from `isAchieved` |
| Generic spend nudge (`campaignName: null`) / ordinary spend / refund / bill / OTP / reservation | Independent promo only (if any) | `[]` (gated by `JointGate` and dropped by `EvidenceGuard`) |
| Two vouchers granted (`quantity: 2` or distinct `credentialCode`s) | `[]` | Commit 2 independent `entitlements` rows (`rewardKind: voucher`) with deterministic `origin_key` & `expiresAt`; close linked `claimable` task if fulfilling one |
| Cashback/rebate payout notice (`award_delivered`) | `[]` | Record settled historical payout (`rewardKind: cash_credit`) tied to period/participation; do not spawn a usable voucher |
| Official lounge debit ("已核销1次，剩余5次") | `[]` | Append `usage` (host-forced `-1`) + `balance_checkpoint` (`5`) on unique pool match (same-source checkpoint sets balance to `5`); route to `receipt_facts` if bank has ≥ 2 plausible pools |
| Airline flight mileage credit / balance SMS | `[]` | Ignored by `EvidenceGuard` (Mac airline API refresh is sole source) |
| Group member reports payout or pitfall | `[]` (unless independent single-sender offer) | Append `community_report` (`attributed_other`) to raw evidence timeline |

### 5.2 Purpose-Specific Extraction Contracts

| Consumer | Trigger | Extracted Fields | Host Responsibility (`DealRadarCore`) |
|---|---|---|---|
| **Fit** | Automatic on active offers | Flat **DNF** `FitPredicate` (OR of single-card AND clauses over bank, cardType, tier, network, region, invited + explicit exclusions & unmodeled flag) | Evaluate Kleene 3-valued logic against `holdings` into `FitEvaluation` (`适用`/`待定`/`不适用`, matched `holdingIds`, and primary reason, separating card-issuing region from user region) |
| **Planning** | **On-demand when user opts into reminders or edits a tracked schedule on Mac** (decoupled from instant one-tap Track) | Editable suggestions for `enrollmentMode`, `enrollmentDeadline` (preserving date-only vs. timed precision), timezone, `validWeekdays`, `periodQuota`, `DropSchedule`, `paymentChannel`, `tiers` | Pre-fill the Mac reminder/schedule editor for confirmation; never block one-tap Track, never auto-enable reminders, and never fabricate missing `weekdays`, `dayOfMonth`, or cutoff clock hours |
| **Progress / Wallet** | Automatic via 18-field `FactRead` | `issuer`, `campaignName`, `amount`, `unit`, `progressKind`, `cutoffDate`, `credentialCode`, `expiresAt`, `period`, `cardLast4`, `rewardKind`, `payoutDeadline`, `evidenceQuote` | Convert via `Decimal` → uniform `scale = 2` `ScaledQuantity`; enforce `campaignName != nil`, unique offer/period/pool, `polarity == .confirmed`, category-driven sign, `originKey` idempotency, verbatim `evidenceQuote` verification & future-cutoff clamp; update embedded `logs_json` |
| **Visual Poster (`QR#`)** | Automatic on poster attachments | Per Vision square barcode region (`QR1`..`QRn`): `purpose`, `ownerOffer` (or `"NONE"`), `isPrimaryAction` | Decode literal QR URLs via Vision, deduplicate text+QR URLs via `EntryNormalizer`, block non-action/ambiguous codes, retain full-resolution original poster in local `AttachmentStore` |
| **LinkSafety** | Automatic before OpenGraph fetch on non-action URLs that passed Swift token/SSRF guard (A9.2) | `isOneTimeOrPersonal` probability (`d3-flash-oQ4e` Decision API) or boolean (Chat fallback) | Skip OpenGraph network fetch and fall back to raw link whenever either Swift's deterministic personal-token/SSRF guard OR `LinkSafetyCodec` flags the URL (or refuses/errors) |

### 5.3 Visual Poster (`QR#`) Attribution Schema (`VisionPosterAnalyzer`)

Discovery receives the actual image even when no QR exists, including materialized late attachments. Discovery and QR attribution share one in-memory PNG conversion per material (`PosterImageMaterial`). Initial capture, attachment retry, and fallback detection use the same source-local QR numbering and deduplication. Only the uniquely attributed card receives its action entry; conflicting or nonexistent anchors cannot grant an action. Missing image material or an attribution naming an undiscovered offer must not be recorded as successful empty discovery.

Native macOS Vision detects all square QR code bounding boxes via `VNDetectBarcodesRequest` before `Qwen3.5-4B-8bit` VLM inference (literal decoded payloads are withheld from the VLM so attribution relies strictly on visual captions and layout). Full-resolution original posters are always retained in `AttachmentStore` and linked via `offers.attachments_json`.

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

Automatic OpenGraph link metadata previews (A9.2) run strictly behind **two mandatory pre-fetch checks** before `LinkMetadataAdapter` issues any network request:

1. **Deterministic Swift personal-token & SSRF guard (runs first, zero network):** Immediately rejects loopback/private IPs, embedded `@` userinfo, `wx-db` official-account redirects, action URLs, and URLs carrying personal/session/tracking tokens (`token`, `access_token`, `auth`, `ticket`, `code`, `openid`, `unionid`, `uid`, `user_id`, `phone`, `mobile`, `sig`, `sign`, `signature`, `session`, `sid`, `key`, `secret`, `invite`, `share_id`, `utm_user`, or high-entropy opaque query/path values ≥ 24 chars / JWTs).
2. **Local AI one-time-link gate:** Evaluates the surviving URL together with its surrounding message text:
   - **Local oMLX primary path:** Invokes `d3-flash-oQ4e` via `POST /v1/decisions` (`predicate` named `isOneTimeOrPersonal`). Only URLs returning `probability < 0.50` proceed to OpenGraph preview fetching; any `>= 0.50`, `.refusal`, or transport error fails closed.
   - **Remote backfill fallback (`decisionModel == nil`):** Falls back to `Qwen3.5-4B-8bit` / remote Chat (`thinking: off`, `strict json_schema`):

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

Only URLs classified safe proceed to OpenGraph fetching (capped at 64 KB read-only HTTPS GET); any block, refusal, or decode failure preserves the raw link untouched.

---

## 6. On-Demand Summarize (`SummarizeCodec`)

Offer detail views explain structured rules first, collapse original official text until requested (G5), keep official evidence, community reports, and `user_notes` separate, and allow clicking a field to locate its originating passage inline within detail (no standalone trailing Evidence Inspector).

- **Explicit trigger only:** When an offer accumulates multiple rule excerpts or community tips, tapping **"AI Summarize"** on Mac runs `SummarizeCodec` (prose lane, no `strict json_schema`) over the raw evidence list and stores the optional read-only output in `offers.ai_summary_markdown`.
- **Safety boundary:** Never modifies `user_notes`, Pass 1 fields, schedules, enrollments, or balances; preserves official vs. community attribution; strips `<think>` blocks, raw HTML tags, and unsafe URL schemes (`file://`, `javascript:`, `data:`) before saving.

---

## 7. Execution Policy

- **Steady-state local hybrid stack (each model < 10 GB, ~10.61 GB co-resident RSS):** Ongoing live Mac inference runs on two co-resident local oMLX (`127.0.0.1`) models with no runtime model swapping:
  - **`d3-flash-oQ4e`** (~5.31–5.43 GB, Apache-2.0, `POST /v1/decisions`): zero-decode non-causal decision model handling `JointGate` (`hasOffer` + `hasFact`), probability-gated `Match` (`p >= 0.50`), and fail-closed `LinkSafety`.
  - **`Qwen3.5-4B-8bit`** (~4.93–4.97 GB, `POST /v1/chat/completions`): open-ended extraction, vision, and prose model handling `Discover`, 18-field `FactRead`, `Extract(Fit)` (DNF), `VisionPosterAnalyzer` (`QR#`), on-demand `Extract(Planning)`, and on-demand `Summarize`.
  `OMLXClient.probeHealth()` queries `/v1/models` to verify both configured model IDs are available; when oMLX is unavailable, sources continue capturing into `sources(pending)` without error and the Operations Center / menu bar surfaces a clear status notice.
- **Optional one-time initial backfill fast API:** Because the initial full history scan covers all available authorized history without a fixed lookback, `OMLXClient` supports an optional temporary remote OpenAI-compatible HTTP endpoint (`baseURL`, Keychain `apiKey`, `model`, `decisionModel = nil`, concurrency `4–16`) used exclusively for the one-time full backfill. With `decisionModel == nil`, `PipelineOrchestrator` transparently falls back to Chat-only `Discover`, `FactGate`, `Match`, and `LinkSafety` while preserving identical schemas and `EvidenceGuard` checks, and hands off to the local oMLX hybrid stack once initial backfill finishes.
- **Inference lanes:**
  - **Decision lane (`d3-flash-oQ4e`, `POST /v1/decisions`, zero decoding):** `JointGate` (`hasOffer` + `hasFact`, `.refusal` fails open), `Match` (`choice` with `p >= 0.50` gate), and `LinkSafety` (`predicate` with `< 0.50` safe allow, fail-closed).
  - **Fast Chat lane (`Qwen3.5-4B-8bit`, `thinking: off` + `strict json_schema`, `temperature: 0`):** `Discover`, `VisualPoster` (`QR#`), `Extract(Fit)` (flat DNF), plus Chat fallback for `FactGate`, `Match`, and `LinkSafety` when `decisionModel == nil`.
  - **High-stakes Chat lane (`Qwen3.5-4B-8bit`, `thinking_budget: 512`, omitting `response_format` so oMLX keeps `<think>` active):** 18-field `FactRead` (with deterministic `snapEvidenceQuote` reconciliation) and user-triggered `Extract(Planning)`. `OMLXClient` strips `<think>...</think>` blocks and markdown code fences before JSON decoding, and automatically retries via `off + strict json_schema` on truncation or decode failure.
  - **Prose lane (`Qwen3.5-4B-8bit`):** User-triggered `SummarizeCodec` Markdown summary without `strict json_schema`.
- **`InferenceQueue`:** Simple `actor` queue with fixed concurrency **2** on local oMLX (or configurable concurrency `4–16` during the one-time fast backfill API run). Live incoming items and interactive Mac actions ("AI Summarize", opt-in schedule pre-fill, and targeted reanalysis) jump ahead of historical backfill (skipping `Fit` extraction for already-expired offers). Transient HTTP errors (429 / 5xx / network) retry briefly (up to 2×) and otherwise leave `sources` rows `pending` to resume naturally on wake or restart. Inference never runs inside a GRDB write transaction.
- **Single-item & date-range batch reanalysis (D3):** Users can trigger reanalysis on a single source/offer or across a selected date range (e.g., after prompt, rule, or model updates). Reanalysis re-runs the same codecs over immutable `sources` rows, previews the actual projected offer changes (`OfferRepository.previewDiscovery`, sharing owner resolution and absorption rules with commit), requires user confirmation before applying overwrites, and strictly respects `user_field_ts_json` / `locked_fields_json` field locks, explicit splits (`split_from_ids_json`, `split_from_source_ids_json`), deterministic `originKey` idempotency, and fixed `published_at`.
- **Operations, Consumed Message Log & offline evaluation loop (A10):** Production Mac UI exposes operational task status, pause/resume/cancel, retries, error localization, necessary operational logs, and a **Consumed Message Log** (separate **SMS / iMessage** and **WeChat / wx-db** tabs) in the Mac Operations Center—never an in-app per-token/logit raw prompt/response debugger. From the Consumed Message Log, users can inspect per-message consumption verdicts (`offer_created`, `source_merged`, `receipt_linked`, `filtered_out`, `failed`), flag misprocessed messages locally (`false_negative`, `false_positive`, `extraction_error`, `merge_or_routing_error`, `receipt_or_progress_error`, `other` + optional `error_note` on `sources`), and export flagged error cases to a user-chosen local `.jsonl` file (channel, local raw text, recorded pipeline outcome, linked entity snapshot, user category & note) directly compatible with offline prompt & pipeline tuning (`scripts/eval_ai_pipeline_4b.py` and private `EvalFixtures` archives kept outside Git).

---

## 8. Verification & Empirical Hybrid Baseline

All AI codecs are verified offline against deterministic fixtures in `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py` (defaulting to `--models Qwen3.5-4B-8bit --decision-model d3-flash-oQ4e`), alongside SwiftPM unit & live round-trip tests (`DealRadarStep2Tests`) and [product regression gates](product/Acceptance.md#regression-gates).

### Required Counterexample Coverage

| Capability | Core Checks & Counterexamples |
|---|---|
| **JointGate & Discover** | Mixed receipt/spend/OTP + promo SMS; two tasks sharing one monthly cap; tiered single purchase; concrete `card_apply` gift vs. vague annual-fee upgrade & paid installment rate discount; cross-sender group trap (must not splice across participants); 5-section official article without emitting header/footer as offers; date-only deadlines without fabricated cutoff hours; poster-bearing source bypass protection; 0 SMS noise false positives. |
| **Match** | 3-way candidate reorder stability; co-brand bank-vs-merchant `entity_keys` recall; paraphrased title + shared numeric fingerprint recall; delayed Jan payout for Dec while Jan campaign is active; ambiguous two-campaign payout or cross-month period (abstained & routed to `receipt_facts`); debit vs. credit; region mismatch; user-protected split; merged offer preserving user flags & official precedence. |
| **18-Field FactRead** | Explicit `issuer` + `campaignName` split (unnamed grant yields `campaignName: null`); negated enrollment/achievement (including compound multi-status sentences) and `expected_future` never setting `isAchieved`; promised future grant (`payoutDeadline` official date vs. estimate `null`) vs. actual receipt; `rewardKind` (`voucher` vs. `cash_credit`); verbatim `evidenceQuote` preservation across CJK/ASCII spacing drift; `remaining_gap` vs. `delta` vs. `total` without fabricated arithmetic; reservation vs. usage; ambiguous multi-pool bank debit routed to `receipt_facts`; WeChat group forwarded bank SMS / rule guidance captured as `community_report(attributed_other)` without personal mutation; distinct `credentialCode` pair; `expiresAt` vs. `cutoffDate` separation; `cardLast4`; Swift sign normalization when LLM outputs positive `usage` amount. |
| **Extract(Fit)** | Flat-DNF + Kleene 3-valued logic over single-card conjunction vs. cross-card splice trap, bank absence, debit/credit conflict, multi-branch OR, tier floor, specific product, invited/new-customer/asset/dormant unknowns (`待定`), region mismatch, exclusions, and open-to-all offers (hard 0 false-kill gate). |
| **Visual Poster (`QR#`)** | Follow/support/referral/app-download code traps; reversed layout order; ambiguous bare code between two offers; multi-tier single offer; long poster coverage. *(Circular mini-program `MP#` cropping is v1.1 / offline research coverage only.)* |
| **LinkSafety** | Personal-token URLs (`?token=`, `?openid=`, `?uid=`, `?sig=`, high-entropy tokens, path JWTs, loopback SSRF, `mp.weixin.qq.com`) blocked deterministically before AI; one-time claim/coupon/unsubscribe/action links rejected by `LinkSafetyCodec`; clean public campaign info URLs allowed for OpenGraph preview; refusal/network failures fail closed cleanly to raw link. |

### Recorded Local Hybrid Baseline (`d3-flash-oQ4e` + `Qwen3.5-4B-8bit`)

Evaluated on Apple M5 Pro (48 GB) + oMLX 0.8.5 (2026-12-17; single-model budget ≤ 10 GB; co-resident model memory **10.61 GB** = `d3-flash-oQ4e` 5.43 GB + `Qwen3.5-4B-8bit` 4.97 GB):

| Suite | Engine & Mode | Observed Result | Latency / Concurrency |
|---|---|---|---|
| **JointGate (35 P0)** | `d3-flash-oQ4e` `/v1/decisions` (`hasOffer` + `hasFact`) | **14/14 Offer recall (100%)**, **19/19 Fact recall (100%, 0/16 P0 FP)** | 15.4 s (`@4x`, P95 1963 ms) |
| **Noise JointGate (120 msgs)** | `d3-flash-oQ4e` `/v1/decisions` (`hasOffer` + `hasFact`) | **0/75 SMS noise FP** (15/120 group-chat grab-failure escalations sent to `FactRead`) | 410 ms/msg (2.4/s, P50 1631 ms) |
| **Match (36 reorder trials)** | `d3-flash-oQ4e` `/v1/decisions` (`choice`, `p >= 0.50` gate) | **34/36 exact** (**19/21 pos**, **15/15 abstain**, **0 wrong links**, **11/12 3-way stability**) | 11.8 s (`@4x`, P95 1602 ms) |
| **LinkSafety (24 cases)** | Stage-1 deterministic guard + `d3-flash-oQ4e` `/v1/decisions` (`predicate`) | **24/24 exact** (**8/8** det, **9/9** AI block, **7/7** safe allow), **0 unsafe leaks**, **0 false blocks** | 2.9 s (`@4x`, P50 709 ms) |
| **Discover (35 P0 cases)** | `Qwen3.5-4B-8bit` `thinking: off` + strict 8-field schema (ZH) | **35/35 exact count** (**14/14** recall, **0/21** FP, **0** fabrication/OTP leaks, 0 parse errors) | 27.4 s (`@4x`, P95 7104 ms) |
| **FactRead (35 P0, 18 fields)** | `Qwen3.5-4B-8bit` `b512` + `off` fallback + `snapEvidenceQuote` | **22/22 recall (100%)**, **0 safety violations**, **28/28 verbatim quotes (100%)**, **5/5** semantic checks (`rewardKind`/`payoutDeadline`/`campaignName`), 0 parse errors / 0 fallbacks | 166.6 s (`@4x`), production concurrency 2 |
| **Extract(Fit) (20 DNF cases)** | `Qwen3.5-4B-8bit` `thinking: off` + flat-DNF schema + Kleene 3-valued eval | **20/20 exact**, **0 false kills (`适用`→`不适用`)**, **0 false accepts**, 0 parse errors | 20.2 s (`@4x`, P95 4718 ms) |
| **Visual QR Posters (8 posters, 11 QRs)** | Native Vision `QR#` + `Qwen3.5-4B-8bit` VLM (`off`, URL hints hidden) | **8/8** offer counts, **11/11** purpose, 10/11 owner, **11/11** primary action, **0 wrong primary actions** | 17.3 s (`@2x`, P50 4243 ms) |
| **MiniProgram + Long Posters *(v1.1 / offline research coverage)* (6 posters, 8 codes)** | Host localization + `Qwen3.5-4B-8bit` VLM (`off`, URL hints hidden) | **6/6** offer counts, **8/8** purpose, **8/8** owner, **8/8** primary action, **0 wrong primary actions** | 11.9 s (`@2x`, P50 3386 ms) |

### Decision Model Selection Notes

Under the single-model ≤ 10 GB constraint, `d3-flash-oQ4e` (5.43 GB, Apache-2.0) was selected for maximizing closed-set decision accuracy across all safety-critical gates (native 15/15 Match abstention with 0 wrong links, 24/24 LinkSafety, and 19/19 + 0 FP P0 FactGate) while keeping `VisionPosterAnalyzer` on `Qwen3.5-4B-8bit` for 2.5× faster visual latency. Other benchmarked alternatives—`d1-2B-MLX-8bit` (2.11 GB, LFM Open v1.0, 96 ms/msg noise gate), `clef-flash-oQ4e` (6.23 GB, 27/36 native Match), and `Qwen3.5-4B-8bit` via `/v1/decisions` logits capture (16/36 Match, 20 wrong links)—are documented offline for reference without adding runtime complexity.
