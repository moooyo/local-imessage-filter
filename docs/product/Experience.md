# Native experience and operations

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Navigation and presentation

**A1 and G1.** On Mac, make Discovery, Tracking and Benefits the main workspaces, with Today always available in the sidebar. On iPhone, open Today by default and offer four tabs in order: Today, Discovery, Tracking, Benefits. A specific notification or search result opens its target instead. Provide access to profiles, search, notifications and settings without adding more primary spaces. All essential flows must work in the main apps without a newly provisioned App Group.

Use native Liquid Glass for navigation and controls, not layers of translucent text. Use legible, predominantly opaque content surfaces. Reserve custom components for business needs such as tier progress, credential presentation and shared usage. Lead with what matters now, not a decorative photo or immersive header. Show real logos, card art, posters and codes where functional. Do not fabricate branded materials.

Support light and dark appearances, scaled text, reduced transparency, keyboard focus and assistive navigation. Status, urgency and selection must not depend on color alone. Retain readable amounts, units, dates and accessible action names at large text sizes. Provide a discoverable alternative to gestures and shortcuts. Empty, loading, filtered-out, offline and failed states must be distinguishable; a failed fetch is not a zero balance.

**G2.** Default Mac browsing to standard 3-column `NavigationSplitView` (sidebar, list and detail) with an optional trailing Evidence Inspector and a separate native Settings window. Remember selection and column widths. *(Independent side-by-side comparison windows defer to v1.1.)*

**G3.** Keep the primary destinations fixed in the v1 sidebar (Today, Discovery, Tracking, Benefits, Holdings), with source health and sync status at the bottom and developer tools out of ordinary navigation. *(Custom sidebar pinning and reordering defer to v1.1.)*

## Onboarding

1. On first Mac launch, open the main window. Offer a new library or recovery from a local SQLite snapshot backup (showing filename, timestamp and size) or existing CloudKit library before starting a new scan. Check permissions and originals before resuming an existing library; do not treat pairing as a new installation of every source.
2. On a new library, allow manual use immediately. Configure local oMLX (`Qwen3.5-4B-8bit`), optional temporary fast remote OpenAI-compatible API for the one-time initial backfill, and source permissions independently. Explain Messages coverage and let the person explicitly choose wx-db groups and subscriptions. Never imply that a missing upstream connection is a completed scan.
3. As soon as an authorized source and analysis are ready, start its [resumable full scan](Discovery.md#initial-and-ongoing-acquisition). Give new material priority. Show live and historical work separately. Allow cancellation and continuation without counting unread material as processed.
4. Offer a dismissible checklist for profile, interests, notifications, optional phone pairing and backup. These tasks can proceed while scanning. Skipped card setup is not an empty confirmed catalog. On setup or later edits, recompute applicable opportunities without requiring resubmission of the original material.
5. Show useful results progressively. Newly found historical records must not overwhelm Today. Explain missing permissions and allow later setup without discarding manual entries. On iPhone, focus setup on pairing, local availability and notifications, not source or model configuration.

## Today

Today answers what the person can do now or soon. Prioritize urgent deadlines and imminent releases. Include relevant enrollment, progress tasks, claims, outstanding awards, expiring benefits and consequential questions. Make future dates accessible. Show the object, applicable period, deadline, reason and next action; distinguish opening an entry from confirming an outcome.

**G6.** Present Today in a clean fixed priority order in v1: **Needs Confirmation** (Mac only, for ambiguous `pending_facts_json` receipts) → **Expiring Wallet Items** → **Tracked Deadlines & Drops** → **Active Progress**. Omit empty sections, deduplicate actions cleanly across sections, and present a useful empty state. Completing an action removes it everywhere locally first and remotely after sync. *(Customizable Today module reordering and per-module limits defer to v1.1.)*

## Discovery and detail

**G4.** Combine [feed scope](Discovery.md#recognition-and-attention) with chronological or institution browsing in a single clean **standard** list density in v1 (showing institution, offer, benefit, short condition/eligibility, nearest relevant time/state, and tracked/saved indicators), remembering the browsing mode per device and preserving selection. *(Compact/detailed density permutations defer to v1.1.)*

**G5.** Use a single progressively disclosed detail page. Put the benefit, current action, personal fit, key terms and deadline first. Show what is known, missing or excluded and why. Then reveal relevant periods, thresholds, tiers, entries, instructions, official sources, community reports, changes and history as needed. Omit empty sections. Keep official claims separate from experience reports.

A person must be able to inspect the evidence behind a field, not just the generated description. The optional trailing Mac inspector should locate the supporting passage, PDF page or poster region where available, with source, date and applicable version. Use a sheet or pushed view on iPhone. If only an excerpt remains, label it as such. Show missing originals and retrieval availability accurately. Developer traces are separate from ordinary evidence.

## Tracking and calendar

**G7.** Default to one row per campaign in All. Support nonexclusive filters for pending enrollment, in progress, awaiting claim, awaiting payout and history. Summarize the most urgent next action without hiding older outstanding periods or independent tiers. Allow a quick progress update with a visible period, goal, unit and applicable date. A direct action must resolve to a specific target or ask for one.

The alternate calendar shows actual enrollment windows, drops, progress boundaries, claim deadlines and expected settlements, distinguishing actionable occurrences from informational dates. Use a full month on Mac and a compact month with day agenda on iPhone. Open the matching period and tier from a date. Skipping one Friday must not remove the month. A month boundary must not move an old payout into a new goal. See [period examples](Participation.md#required-examples).

## Wallet and profiles

**G8.** Provide two core Benefits wallet views in v1: **By Expiry** and **By Card / Account**, combined with status filters and favorites. Show shared limits explicitly and count each distinct [pool or instance](Participation.md#allowances-and-usage) once in any total. *(Additional scenario, institution and benefit-type views defer to v1.1.)*

Lead benefit detail with current usability, remaining value, expiry and the entry or credential. Follow with instructions, restrictions, account, evidence, usage and reset history. Make it easy to distinguish an actual voucher from a periodic right to claim one. For unavailable credentials, say whether retrieval or a live external app is needed. Never suggest that a saved dynamic code guarantees entry.

**G9.** Institution profiles connect the person's cards and accounts with dedicated and shared rights, relevant discoveries, tracking, tasks and reference materials. Support filtering and pinning. Offer compact lists (Mac default) and card artwork (iPhone default). Use verified issuer or user-provided artwork; otherwise use available issuer identity, product name and optional last four digits. Do not require a full profile. Request missing details when they affect a concrete decision and explain which condition depends on them. Show proposed changes and affected rights before consolidating cards or changing ownership.

## Search and questions

**A6 and G10.** Provide a quick search shortcut (⌘K) on Mac and native SwiftUI `.searchable(tokens:)` on both devices, backed offline in memory by `LocalSearchEngine` (`NLTokenizer` + Pinyin + `IssuerRegistry` alias + domain synonym scorer). Offer combinable token filters (institution, card, status, category, date, region, attention, eligibility) and dynamic saved queries. Local search must work completely offline without a model, network or awake Mac.

*(System `CoreSpotlight` / `⌘Space` indexing and explicit natural-language AI Q&A are deferred to v1.1.)*

## Import and manual creation

**G13.** Provide a focused Mac import sheet in v1 accepting pasted text, links, images or PDFs, showing a proposed preview of additions/updates for confirmation before commit. *(Multi-batch drag-and-drop regrouping and unfinished draft recovery defer to v1.1.)*

**A7 and A8.** On iPhone, a toolbar add action creates a lightweight activity, task, benefit, voucher or allowance with an optional note, link or photo (`attachments_json`). Save locally without waiting for Mac. Attachments sync via CloudKit `CKAsset` and neither adding one nor syncing it starts or queues Mac AI import.

## Device interactions

**G14.** Use direct buttons in Today, swipe and long-press actions in Discovery, inline progress in Tracking and quick credential access and usage in Benefits. A native floating detail bar presents one or two state-specific actions. Put secondary actions in a menu. Distinguish recording signup, claim, delivery and actual use. Require an explicit quantity for multiple uses, confirm consequential or ambiguous changes and prevent permanent deletion by full swipe. Deduplicate repeated taps, provide Toast undo and show pending sync without blocking the local action.

**G15.** Support standard native keyboard navigation, confirmation previews and Toast undo on Mac without background clipboard monitoring. *(Continuous single-key review mode, multi-window Quick Look comparison and optional global clipboard shortcuts defer to v1.1.)*

## Background operation and diagnostics

**G11.** The Mac main window and menu bar companion coexist. Optional launch at login starts in the background. Show the Dock icon while a window is open; optionally hide it after the last window closes. Closing a window leaves acquisition and planning running. Explicit Quit stops application processing. Do not promise new analysis during sleep or after quit. On wake or relaunch, reconcile gaps and show last successful coverage. Existing system-scheduled reminders are distinct from new processing.

The menu bar provides upcoming actions, quick import, source and sync health, pause and resume, and shortcuts back to the workspace. An urgent countdown is optional. Settings cover sources, models, interests, notification rules, pairing, backups, retention and developer mode. Keep routine status understandable without diagnostic vocabulary.

**A10.** The Mac operations center shows source availability, last successful read and analysis, current and pending jobs, failures, retry state, sync and backup freshness. Show live, historical and experimental work separately. Prioritize live work. Allow pause, resume, cancellation and scoped retries without silently skipping data. Explain whether a problem is missing input, delayed processing, an unresolved interpretation, failed persistence or a transfer failure. iPhone needs only freshness, sync, offline availability and relevant problems.

Developer mode adds actual model and prompt versions, supplied context, request, raw response, validation decisions, applied rules, outcome reasons, latency and token usage where supplied. Mark unavailable fields rather than inventing them. Allow inspection, on-demand reanalysis and deliberate capture of evaluation cases. Diagnostic visibility does not enable indefinite recording. Follow the [retention rules](Records.md#retention-and-deletion) and [review policy](Records.md#correction-and-review).
