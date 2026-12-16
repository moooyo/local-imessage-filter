# Rewards Filter — Product Requirements

**Personal v1 · 2026-12-16 · Approved product direction, not a release claim**

Rewards Filter helps one person find offers, decide which ones they can enter, remember when to act, and keep an accurate inventory of benefits. It runs on one Mac, with an optional iPhone companion. The existing package and target names use DealRadar.

This document and its linked specifications define the target product. They supersede the product assumptions in the archived [v0.2 design](archive/PRD_AND_ARCHITECTURE.md), [MVP interface](archive/UI_DESIGN_SPEC.md) and earlier implementation proposals. The [design brief](STEP4_UI_DESIGN_BRIEF.md) and [interactive reference](design/index.html) illustrate this contract. A feature described here is not necessarily available in the current build. No model, database layout, transport implementation or migration of existing personal data is approved merely by adopting this PRD.

## How to use this specification

| Read | Question it answers |
|---|---|
| [Decision register](product/Decisions.md) | Which of the stable decisions and conflict rulings governs a change, and how do we test it? |
| [Discovery, evidence and personal fit](product/Discovery.md) | What enters the library, what belongs together, and what is relevant to this person? |
| [Participation and benefits](product/Participation.md) | How do schedules, progress, rewards, shared allowances and consumption work? |
| [Notifications and pending actions](product/Notifications.md) | When should the person be interrupted, on which device, and what can they do? |
| [Record integrity and recovery](product/Records.md) | What survives corrections, synchronization, deletion and recovery from trash? |
| [Experience and operations](product/Experience.md) | What can the person see and do on each device, including when disconnected? |
| [Acceptance and capability validation](product/Acceptance.md) | What observable results are required, and which capabilities need external evidence? |

The decision register maps stable IDs to an owning section and a scenario. **Q1–Q4 take precedence in their specific conflicts.** Elsewhere, the detailed requirements govern; examples illustrate them and do not create additional defaults. “Must” and “must not” are acceptance requirements. “Default” is initial behavior subject to the stated overrides. “May” permits an implementation choice. Product changes must update the affected decision, specification and acceptance criteria together. Preserve IDs rather than renumbering unrelated decisions.

## Intended outcome

Discovery is the reason to open Rewards Filter on **both** devices. Someone receiving hundreds of messages can browse one trustworthy activity per opportunity, understand their personal eligibility and decide whether to save or track it. Weeks later they can distinguish a past award still owed from this month's progress, or see exactly what remains across two linked cards.

| Primary space | Unit of attention | Default ordering and purpose |
|---|---|---|
| Discovery | An opportunity, not a source message | Original publication time, newest first. What is relevant, what is the benefit and do I qualify? |
| Tracking | One campaign with separately addressable periods, occurrences and awards | Most recently added first. What have I decided to manage and what is still outstanding? |
| Wallet | A card, account, membership, entitlement, allowance or instance | By Card / Account first; By Expiry as an alternative. What do I own, what remains and what expires? |

The temporary pending panel answers what needs attention in the next seven days. It is neither a fourth inventory nor a home page. A quiet empty panel is a good outcome. Institutions provide cross-space access to the same records, offers first. Mac restores the workspace; iPhone cold-starts in Discovery and resumes in place. Follow [native experience](product/Experience.md) for device-specific behavior.

## Scope and exclusions

- Recognize genuine net-positive opportunities from authorized sources broadly. Match automatically against relevant institutions, cards, platforms and providers. Show Discovery and Favorites only. Keep unresolved eligibility visible as Pending, definite ineligibility behind a filter and unassociated genuine offers in Global search. One explicit dismissal hides only that activity, retaining its saved relationship. Do not require manual interest configuration.
- Keep eligibility, attention, saving, tracking, enrollment, earning, claim, delivery and use separate. One-tap tracking starts immediately with reminders off for remaining supported occurrences in this period. Direct personal official evidence can establish participation without a prior offer. Direct entitlement creation does not require a campaign or a card. A shared pool counts once, regardless of how many cards can access it.
- Automate campaign progress only for unambiguous personal official notices that explicitly name the campaign. Intermediate progress is optional manual information. Never infer progress from ordinary transaction or refund alerts. Use Mac official airline APIs only for automatic mileage refresh. No payment advice, purchase matching, spending optimization or general financial management.
- Never submit enrollment, claim or redemption on the person's behalf. Opening a link is navigation. Confirming a real-world action records a fact. Undo corrects the record, not the external action. No reservations, cancellations, refunds or returns.
- Do not build a nationwide card catalog, paid subscription manager, software license tracker or stored-value portfolio. A membership granted as a benefit is in scope. No autonomous account discovery, continuous bank-site monitoring, direct WeChat acquisition, phone AI, new App Group, WebDAV, additional active Macs or automatic device takeover.
- No app-managed snapshots, backup exports, whole-library restore or restore-driven cloud reset. External backups are the user's responsibility. This does not remove original retention, pending local writes, CloudKit synchronization, trash recovery, undo or existing non-backup export scope.

## Product boundaries

| Actor | Owns | Must not assume |
|---|---|---|
| Mac | Source access, model execution, interpretation, personal fit, plan creation, original business materials and operational health | That every user action originated on Mac, or that an AI result can override a personal fact |
| iPhone | Active browsing, offline search, local tracking, personal reminder times, manual actions and lightweight creation | That Mac is online, that opening a link succeeded, or that attached material is an AI import |
| wx-db | Upstream WeChat extraction, source archive and official-account article retrieval | Availability of any specific API, historical depth or original file until verified |
| CloudKit (Private DB) | Optional same-account transfer of the selected library and device actions (or Off for Mac-only use) | Authority to infer outcomes from arrival order or to act as a backup |
| AI provider | Interpretation of supplied material under a user-configured, trusted service | That a trusted service makes all source claims true or all predictions authoritative |

Use the same analysis path, prompts, schemas and deterministic business rules for the one-time initial history scan and ongoing work. Ongoing live analysis runs on a single resident local 4B model on Mac (no runtime model switching, no 9B/35B dependency and no recurring full scans); for the **one-time initial full history scan** only, the user may optionally configure a fast remote OpenAI-compatible HTTP endpoint to complete bulk historical ingestion quickly before returning to local 4B inference. Analysis may suggest relationships and changes; only a validated business operation can alter personal records.

## Shared vocabulary and invariants

| Term | Meaning |
|---|---|
| Source and evidence | A source is a message, article, user input or file. Evidence identifies the specific passage, quoted speaker, page or image region supporting a claim. A generated summary is not another source. |
| Activity, series and rule version | An activity is an opportunity. A series links confirmed recurrences. A version describes terms for a particular audience and effective interval. Similar names alone do not establish continuity. |
| Participation period | A person's participation in a bounded interval under applicable terms. It can remain unsettled after the earning window ends. |
| Occurrence | One scheduled opportunity to act, such as Friday's drop. Several occurrences can share one monthly limit. |
| Goal and tier | A measurable or checklist requirement and an independently evaluated reward threshold. Meeting a goal is not proof of the amount spent or of payout. |
| Award and entitlement | An award is an outcome owed or granted. An entitlement is a personal right, balance, status or usable item. A claim right can produce a distinct usable item. |
| Pool and instance | A pool is the allowance shared by authorized holders or services. An instance is one separately usable item. A card can reference many pools without duplicating them. |
| Personal action | A specific user decision or recorded real-world action, on either device. Re-delivery is not a second action. |
| Evidence time | When something happened, when data was current through, when it arrived, and when it was recorded are distinct. Missing precision must remain visible. |
| Unknown | Evidence is insufficient. Unknown is neither a negative judgment nor an invented zero, positive balance, deadline or successful action. |

The same input may establish several facts; several inputs may confirm one fact. Identity must survive source repetition, reordering, reanalysis, device transfer and restore. A correction must be scoped to what changed. A late notification cannot silently change a different period. Counts, codes, amounts and currencies are exact when stated. Preserve the difference between an explicit zero, a lower bound, an estimate and an unknown value.

## Representative journey

One sender in a selected group shares a June–December offer, posts a poster, then explains which of two codes is the enrollment entry. An official article supplies the monthly rules. The user has an eligible card in a qualifying region. Discovery shows one sourced activity. A tap tracks the remaining current-period occurrences without enabling reminders. The user then enables a signup reminder. The user opens the entry on iPhone and later confirms enrollment. A personal official receipt corroborates it rather than creating a second task.

A manual update records CNY 2,400 through December 14. A later message reporting CNY 1,800 through December 12 does not override it. A notice of achievement does not invent an exact final spend. In January two CNY 25 vouchers arrive for December. The activity has ended; the vouchers have not. One is used offline. After replay and synchronization, one remains usable, one is used, and January has no new enrollment for this series. See [the release journey](product/Acceptance.md#release-journey).

## Readiness and change control

The [application architecture](ARCHITECTURE.md) and [AI recognition pipeline](AI_ARCHITECTURE.md) describe the target implementation. Rewards Filter is a **single-user personal project** built clean-slate for v1 (no legacy migration layer); reliability and operational mechanisms intentionally favor simplicity, native CloudKit private-database sync (`CKSyncEngine`), bounded undo, 30-day trash and local-first persistence over enterprise high-availability or multi-backend protocols.

### Personal v1 scope trim

To keep v1 focused and maintainable for one user, the following capabilities are explicitly simplified, retired or deferred beyond v1 (decision IDs are preserved in [Decisions.md](product/Decisions.md)):

| Area | Decision IDs | Personal v1 posture |
|---|---|---|
| Sync transport & backend migration | **E1, E6, E7** | **CloudKit Private DB or Off only.** WebDAV transport, QR pairing and backend migration (**E7**) are retired. |
| Auto-tracking boundaries | **A3, Participation** | **Explicit-campaign official notices only** (`campaignName != nil`) for campaign progress (intermediate spend is optional manual memo); **Mac official API only** for airline mileage (no mileage SMS parsing); **direct debit/balance updates** for clear official usage SMS without automatic manual-vs-SMS corroboration or Q4 conflict state machine. |
| Evidence vs. automatic Wiki | **A4** | **Raw chronological evidence timeline + dedicated user notes**, with an explicit user-triggered "AI Summarize" button on Mac (no background incremental Markdown Wiki rewriting). |
| External links & card handbooks | **A9.2** | **Guarded OpenGraph link-card metadata preview only** (`og:title`/`og:description`/`og:image`) auto-fetched at ingestion only after passing **both** a deterministic personal-token URL detector and a local AI one-time-link safety gate; no background full-page/PDF scraping; per-product card handbook lookup deferred to v1.1. |
| Scheduled-only reminders | **C1–C10** | [Pending actions and schedules](product/Notifications.md) are separate. Three regular triggers: automatic Wallet expiry (7d + 1d, including verified airline redeemable expiry and qualifying roll-off / evaluation cutoffs), opt-in deadline (1d + 1h), opt-in timed drop (10m). Limited payout checks only after a binding official deadline. No immediate event notifications, digests or notification history. Ordinary off/on; Must Grab only for timed drops. Respect date precision, quiet hours and offline personal schedules. |
| Allowance resets & carryover | **C5, Participation** | Ordinary counted-service pools store current balance + optional manual expiry (no automatic periodic reset or carryover calculation engine); airline redeemable expiry, qualifying roll-off and evaluation cutoff records rely only on verified official refresh data when available—missing dates, expired-login snapshots and manual calibrations are never guessed. |
| User search & poster codes | **G10, Discovery** | **In-app offline search:** SwiftUI `.searchable(tokens:)` backed by in-memory `LocalSearchEngine` (`NLTokenizer`/Pinyin/alias/synonym scorer). *(System `CoreSpotlight` / `⌘Space` indexing defers to v1.1.)* Poster extraction decodes square `QR#` codes via Apple Vision, preserves full-resolution originals, and syncs `attachments_json` to iPhone; circular WeChat Mini-Program auto-cropping (`MP#`) defers to v1.1. |
| Natural-language correction & AI Q&A | **A5, A6, G10** | **Deferred to v1.1.** v1 uses direct form editing (unified per-field `user_field_ts_json`), D3 reanalysis preview, offline `LocalSearchEngine` search/filters, and explicit "AI Summarize". |
| Record protection | **B6, D1–D6, F1–F5** | Keep short local undo, 30-day trash, protected personal fields and previewed reanalysis (one record or a date range). App-managed backups and restore are retired. No production request/response inspector. |
| Flat offer consolidation | **D4** | **Flat evidence absorption:** confirmed matches absorb source-tagged evidence, entries and attachments into the target offer (promoting richer non-user-locked fields and removing the duplicate) rather than maintaining `canonical_offer_id` parent-pointer chains; user splits extract chosen sources into a new offer and record split constraints. |
| Complex compound rules & nested Fit AST | **A2, Participation** | **Pragmatic automation.** Keep flat-DNF single-card fit (`适用`/`待定`/`不适用`) and common schedules; display complex conditional/multi-quarter prose as readable terms & manual checklists. |
| Focused v1 UI | **A1, G1–G15** | Three destinations, one Discovery density, two Wallet views, a temporary pending panel, in-detail source inspection and a dedicated Mac import flow. No institution pins, Wallet favorites or named searches. See [design exclusions](STEP4_UI_DESIGN_BRIEF.md#5-delivery-and-exclusions). |

Validate core business invariants (exact quantities, cutoff dominance, protected edits, Q1–Q4), local 4B model eval fixtures and real device behavior separately using the [acceptance checks](product/Acceptance.md#release-evidence). Unverified upstream integrations (such as wx-db) must expose their actual availability and fallback.
