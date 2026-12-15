# Rewards Filter — Product Requirements

**Baseline 1.0 · 2026-12-15 · Approved product direction, not a release claim**

Rewards Filter helps one person find offers, decide which ones they can enter, remember when to act, and keep an accurate inventory of benefits. It runs on one Mac, with an optional iPhone companion. The existing package and target names use DealRadar.

This document and its linked specifications define the target product. They supersede the product assumptions in the archived [v0.2 design](archive/PRD_AND_ARCHITECTURE.md), [MVP interface](archive/UI_DESIGN_SPEC.md) and earlier implementation proposals. A feature described here is not necessarily available in the current build. No model, database layout, transport implementation or migration of existing personal data is approved merely by adopting this PRD.

## How to use this specification

| Read | Question it answers |
|---|---|
| [Decision register](product/Decisions.md) | Which of the 62 decisions and four conflict rulings governs a change, and how do we test it? |
| [Discovery, evidence and personal fit](product/Discovery.md) | What enters the library, what belongs together, and what is relevant to this person? |
| [Participation and benefits](product/Participation.md) | How do schedules, progress, rewards, shared allowances and consumption work? |
| [Notifications and pending actions](product/Notifications.md) | When should the person be interrupted, on which device, and what can they do? |
| [Record integrity and recovery](product/Records.md) | What survives corrections, synchronization, deletion, migration and restore? |
| [Experience and operations](product/Experience.md) | What can the person see and do on each device, including when disconnected? |
| [Acceptance and capability validation](product/Acceptance.md) | What observable results are required, and which capabilities need external evidence? |

The decision register maps stable IDs to an owning section and a scenario. **Q1–Q4 take precedence in their specific conflicts.** Elsewhere, the detailed requirements govern; examples illustrate them and do not create additional defaults. “Must” and “must not” are acceptance requirements. “Default” is initial behavior subject to the stated overrides. “May” permits an implementation choice. Product changes must update the affected decision, specification and acceptance criteria together. Preserve IDs rather than renumbering unrelated decisions.

## Intended outcome

A person who receives hundreds of messages should be able to open Today, see which actions matter now, and enter the right campaign without reading a whole chat. Weeks later, they should be able to explain why an award is pending, use one of two identical vouchers, and still trust the remaining count after switching devices.

The product must reduce routine maintenance. It must not turn every discovered offer, unanswered question or model disagreement into a user task. An empty Today is valid.

| Space | Unit of attention | Primary question |
|---|---|---|
| Discovery | One discoverable opportunity, with related sources | What is available, and does it apply to me? |
| Tracking | One campaign with independently addressable periods, goals and awards | What did I join, what remains and what am I owed? |
| Benefits | An owned entitlement, claim right, allowance or account | What do I have, how can I use it, and when does it lapse? |
| Today | An actionable occurrence drawn from the three spaces | What needs attention now? |

Today is a view, not a fourth inventory. Cards and accounts supply personal context. Notification history is not a second task list. An offer can appear in multiple spaces without moving, copying or losing its sources.

## Scope and exclusions

- Discover genuine offers across all industries within authorized sources. Personal interest affects visibility, not what qualifies for recognition. Manage financial, travel and everyday benefits, including manually held benefits independent of any message.
- Assess eligibility against the person's cards, memberships, regions, invitations and applicable terms (surfacing uncertain matches as Pending / 待定 rather than guessing). Schedule reminders automatically for explicitly dated owned benefits, and plan campaign enrollment/timed-drop reminders on opt-in when the user chooses to track an offer. Distinguish an opportunity from the person's enrollment, achievement, award and redemption.
- Auto-track campaign progress only from unambiguous official notices that explicitly name a specific campaign (enrollment, progress/gap, achievement, claim or grant); intermediate spend is optional manual memo. Preserve existing Mac official API airline balance refresh as the sole automatic mileage source (no airline mileage SMS parsing). Do not build purchase matching, spend estimation from transaction alerts, payment recommendations, spending optimization or general financial management.
- Never submit an external enrollment, claim or redemption on the person's behalf. Opening an entry is navigation. Confirming an action records a fact; undoing it does not undo the external action. Do not build reservation, cancellation, refund or return workflows for services.
- Do not build a general subscription, software license or stored-value portfolio manager, a nationwide card-product catalog, autonomous account discovery, or continuous monitoring of bank websites. A monthly membership granted as a benefit remains in scope.
- No direct WeChat acquisition, independent iPhone AI, new App Group dependency, WebDAV or multi-backend sync, multiple active Macs or automatic device takeover. Do not expand the existing export formats.

## Product boundaries

| Actor | Owns | Must not assume |
|---|---|---|
| Mac | Source access, model execution, interpretation, personal fit, plan creation, original business materials, diagnostics and backups | That every user action originated on Mac, or that an AI result can override a personal fact |
| iPhone | Local browsing, offline search, existing plans, manual actions and lightweight creation | That Mac is online, that opening a link succeeded, or that attached material is an AI import |
| wx-db | Upstream WeChat extraction, source archive and official-account article retrieval | Availability of any specific API, historical depth or original file until verified |
| CloudKit (Private DB) | Optional same-account transfer of the selected library and device actions (or Off for Mac-only use) | Authority to infer outcomes from arrival order or to act as the only backup |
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

One sender in a selected group shares a June–December offer, posts a poster, then explains which of two codes is the enrollment entry. An official article supplies the monthly rules. The user has an eligible card in a qualifying region. Discovery shows one sourced activity; Tracking plans the next manual enrollment. The user opens the entry on iPhone and later confirms enrollment. A personal official receipt corroborates it rather than creating a second task.

A manual update records CNY 2,400 through December 14. A later message reporting CNY 1,800 through December 12 does not override it. A notice of achievement does not invent an exact final spend. In January two CNY 25 vouchers arrive for December. The activity has ended; the vouchers have not. One is used offline. After replay, synchronization and recovery, one remains usable, one is used, and January has no new enrollment for this series. See [the release journey](product/Acceptance.md#release-journey).

## Readiness and change control

The [application architecture](ARCHITECTURE.md) and [AI recognition pipeline](AI_ARCHITECTURE.md) describe the target implementation. Rewards Filter is a **single-user personal project** built clean-slate for v1 (no legacy migration layer); reliability and operational mechanisms intentionally favor simplicity, native CloudKit private-database sync (`CKSyncEngine`), local snapshots and pragmatic recoverability over enterprise high-availability or multi-backend protocols.

### Personal v1 scope trim

To keep v1 focused and maintainable for one user, the following capabilities are explicitly simplified, retired or deferred beyond v1 (decision IDs are preserved in [Decisions.md](product/Decisions.md)):

| Area | Decision IDs | Personal v1 posture |
|---|---|---|
| Sync transport & backend migration | **E1, E6, E7** | **CloudKit Private DB or Off only.** WebDAV transport, QR pairing and backend migration (**E7**) are retired. |
| Auto-tracking boundaries | **A3, Participation** | **Explicit-campaign official notices only** (`campaignName != nil`) for campaign progress (intermediate spend is optional manual memo); **Mac official API only** for airline mileage (no mileage SMS parsing); **direct debit/balance updates** for clear official usage SMS without automatic manual-vs-SMS corroboration or Q4 conflict state machine. |
| Evidence vs. automatic Wiki | **A4** | **Raw chronological evidence timeline + dedicated user notes**, with an explicit user-triggered "AI Summarize" button on Mac (no background incremental Markdown Wiki rewriting). |
| External links & card handbooks | **A9.2** | **Guarded OpenGraph link-card metadata preview only** (`og:title`/`og:description`/`og:image`) auto-fetched at ingestion only after passing **both** a deterministic personal-token URL detector and a local AI one-time-link safety gate; no background full-page/PDF scraping; per-product card handbook lookup deferred to v1.1. |
| Pragmatic 3-trigger reminders & routing | **C2–C5, C8–C10** | **3 core reminder triggers:** (1) automatic wallet expiry (7d + 1d, **Q1**), (2) opt-in tracked offer signup/deadline (1d + 1h), and (3) opt-in timed drop (10m; dual-device offline redundancy for `must_grab`, **Q2**). Routing uses a **static primary reminder device setting** (default iPhone when paired, Mac when sync is Off) with quiet hours and iOS 60-cap foreground reconciliation. Offline morning/evening digests, 6-tier enrollment-duration formulas, lock-screen progress-entry actions (tapping opens the target record directly), and a separate notification-history table are omitted for v1. |
| Allowance resets & carryover | **C5, Participation** | Ordinary counted-service pools store current balance + optional manual expiry (no automatic periodic reset or carryover calculation engine); airline expiry batches come directly from official API responses. |
| User search & poster codes | **G10, Discovery** | **In-app offline search:** SwiftUI `.searchable(tokens:)` backed by in-memory `LocalSearchEngine` (`NLTokenizer`/Pinyin/alias/synonym scorer). *(System `CoreSpotlight` / `⌘Space` indexing defers to v1.1.)* Poster extraction decodes square `QR#` codes via Apple Vision, preserves full-resolution originals, and syncs `attachments_json` to iPhone; circular WeChat Mini-Program auto-cropping (`MP#`) defers to v1.1. |
| Natural-language correction & AI Q&A | **A5, A6, G10** | **Deferred to v1.1.** v1 uses direct form editing (unified per-field `user_field_ts_json`), D3 reanalysis preview, offline `LocalSearchEngine` search/filters, and explicit "AI Summarize". |
| Cross-device field-level undo & lean backups | **D6, F1–F4** | **Simplified.** Short-term in-memory Toast undo for recent actions (no persistent `action_log` table). Backups keep **7 rolling local daily SQLite snapshots** (`dbPool.backup(to:)`) plus manual export and **full-replace restore** (automatic pre-restore safety snapshot + fixed `RewardsFilterZone` reset); 7d+4w tiering, custom NAS incremental mirroring, read-only preview UI and dual-DB merge restore are omitted in v1. |
| Flat offer consolidation | **D4** | **Flat evidence absorption:** confirmed matches absorb source-tagged evidence, entries and attachments into the target offer (promoting richer non-user-locked fields and removing the duplicate) rather than maintaining `canonical_offer_id` parent-pointer chains; user splits extract chosen sources into a new offer and record split constraints. |
| Complex compound rules & nested Fit AST | **A2, Participation** | **Pragmatic automation.** Keep flat-DNF single-card fit (`适用`/`待定`/`不适用`) and common schedules; display complex conditional/multi-quarter prose as readable terms & manual checklists. |
| Focused v1 UI scope | **G2–G9, G13, G15** | **Essential v1 first.** Ship 1 clean Discovery list density, 2 Benefits wallet views (By Expiry / By Card), fixed Today & Sidebar layouts, and a simple Mac Import sheet (paste text / drop image or PDF). Extra densities, customizable Today modules, continuous single-key review mode, side-by-side comparison windows and global clipboard shortcuts defer to v1.1. |

Validate core business invariants (exact quantities, cutoff dominance, protected edits, Q1–Q4), local 4B model eval fixtures and real device behavior separately using the [acceptance checks](product/Acceptance.md#release-evidence). Unverified upstream integrations (such as wx-db) must expose their actual availability and fallback.
