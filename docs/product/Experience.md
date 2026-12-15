# Native experience and operations

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Navigation and presentation

**A1 and G1.** On Mac, make Discovery, Tracking and Benefits the main workspaces, with Today always available in the sidebar. On iPhone, open Today by default and offer four tabs in order: Today, Discovery, Tracking, Benefits. A specific notification or search result opens its target instead. Provide access to profiles, search, notifications and settings without adding more primary spaces. All essential flows must work in the main apps without a newly provisioned App Group.

Use native Liquid Glass for navigation and controls, not layers of translucent text. Use legible, predominantly opaque content surfaces. Reserve custom components for business needs such as tier progress, credential presentation and shared usage. Lead with what matters now, not a decorative photo or immersive header. Show real logos, card art, posters and codes where functional. Do not fabricate branded materials.

Support light and dark appearances, scaled text, reduced transparency, keyboard focus and assistive navigation. Status, urgency and selection must not depend on color alone. Retain readable amounts, units, dates and accessible action names at large text sizes. Provide a discoverable alternative to gestures and shortcuts. Empty, loading, filtered-out, offline and failed states must be distinguishable; a failed fetch is not a zero balance.

**G2.** Default Mac browsing to sidebar, list and detail. Let users resize columns, collapse the sidebar or inspector, and open independent detail windows to compare records. Remember widths, selection and position by workspace. Collapse to fewer columns in a narrow window without losing the route back. The calendar can use the full month with an optional inspector. Operations and evaluation may use the available width. Use a separate native Settings window.

**G3.** Keep the four primary destinations fixed. Let the person pin and reorder institutions, cards, accounts, offers, ongoing tasks, benefit categories and saved searches. Support collapsible groups and hidden secondary destinations. Pins are references; removing one does not delete its target. A missing target must not permit stale actions. Badges count actionable matters, not unread items. Keep source health and sync status at the bottom and developer tools out of ordinary navigation.

## Onboarding

1. On first Mac launch, open the main window. Offer a new library or recovery from a backup or existing synchronized library before starting a new scan. Explain whether the available copy can restore all layers. Verify identity, permissions, originals and pending operations before resuming an existing library; do not treat pairing as a new installation of every source.
2. On a new library, allow manual use immediately. Configure model availability and source permissions independently. Explain Messages coverage and let the person explicitly choose wx-db groups and subscriptions. Never imply that a missing upstream connection is a completed scan.
3. As soon as an authorized source and analysis are ready, start its [resumable full scan](Discovery.md#initial-and-ongoing-acquisition). Give new material priority. Show live and historical work separately. Allow cancellation and continuation without counting unread material as processed.
4. Offer a dismissible checklist for profile, interests, notifications, optional phone pairing and backup. These tasks can proceed while scanning. Skipped card setup is not an empty confirmed catalog. On setup or later edits, recompute applicable opportunities without requiring resubmission of the original material.
5. Show useful results progressively. Newly found historical records must not overwhelm Today. Explain missing permissions and allow later setup without discarding manual entries. On iPhone, focus setup on pairing, local availability and notifications, not source or model configuration.

## Today

Today answers what the person can do now or soon. Prioritize urgent deadlines and imminent releases. Include relevant enrollment, progress tasks, claims, outstanding awards, expiring benefits and consequential questions. Make future dates accessible. Show the object, applicable period, deadline, reason and next action; distinguish opening an entry from confirming an outcome.

**G6.** Allow reordering, hiding, collapsing, setting item limits per module and restoring defaults separately on each device. Omit empty sections, provide access to overflow and present a useful empty state. Deduplicate an action across visible modules after applying visibility preferences. Hiding one module must not hide a candidate that belongs in another visible module, change notification policy or resolve work. Completion removes the pending action everywhere it is shown, locally first and remotely after sync.

## Discovery and detail

**G4.** Combine [feed scope](Discovery.md#recognition-and-attention), chronological or institution browsing, and compact, standard or detailed density. Standard is the initial density. Remember the browsing choice per device and density per device and mode. Preserve selection and reading position when possible; if a filter excludes the selection, explain the change rather than acting on a different record. Support keyboard traversal on Mac and inline expansion of similar activities.

| Density | What the row conveys |
|---|---|
| Compact | Institution, offer, main benefit and nearest relevant time or state |
| Standard | Add a short condition, eligibility and useful tracked, saved or changed indicators |
| Detailed | Add applicable cards, timing, material restrictions and relevant updates without requiring a detail visit |

**G5.** Use a single progressively disclosed detail page. Put the benefit, current action, personal fit, key terms and deadline first. Show what is known, missing or excluded and why. Then reveal relevant periods, thresholds, tiers, entries, instructions, official sources, community reports, changes and history as needed. Omit empty sections. Keep official claims separate from experience reports.

A person must be able to inspect the evidence behind a field, not just the generated description. The optional trailing Mac inspector should locate the supporting passage, PDF page or poster region where available, with source, date and applicable version. Use a sheet or pushed view on iPhone. If only an excerpt remains, label it as such. Show missing originals and retrieval availability accurately. Developer traces are separate from ordinary evidence.

## Tracking and calendar

**G7.** Default to one row per campaign in All. Support nonexclusive filters for pending enrollment, in progress, awaiting claim, awaiting payout and history. Summarize the most urgent next action without hiding older outstanding periods or independent tiers. Allow a quick progress update with a visible period, goal, unit and applicable date. A direct action must resolve to a specific target or ask for one.

The alternate calendar shows actual enrollment windows, drops, progress boundaries, claim deadlines and expected settlements, distinguishing actionable occurrences from informational dates. Use a full month on Mac and a compact month with day agenda on iPhone. Open the matching period and tier from a date. Skipping one Friday must not remove the month. A month boundary must not move an old payout into a new goal. See [period examples](Participation.md#required-examples).

## Wallet and profiles

**G8.** Offer views by use scenario, institution, card or account, benefit type and expiry. Default to card or account on Mac and scenario on iPhone, then remember each choice independently. Combine with status filters, favorites and pins. A transfer service may appear under both travel and airport scenarios. It has one balance, not two. Show shared limits explicitly and count each distinct [pool or instance](Participation.md#allowances-and-usage) once in any total.

Lead benefit detail with current usability, remaining value, expiry and the entry or credential. Follow with instructions, restrictions, account, evidence, usage and reset history. Make it easy to distinguish an actual voucher from a periodic right to claim one. For unavailable credentials, say whether retrieval or a live external app is needed. Never suggest that a saved dynamic code guarantees entry.

**G9.** Institution profiles connect the person's cards and accounts with dedicated and shared rights, relevant discoveries, tracking, tasks and reference materials. Support filtering and pinning. Offer compact lists (Mac default) and card artwork (iPhone default). Use verified issuer or user-provided artwork; otherwise use available issuer identity, product name and optional last four digits. Do not require a full profile. Request missing details when they affect a concrete decision and explain which condition depends on them. Show proposed changes and affected rights before consolidating cards or changing ownership.

## Search and questions

**A6 and G10.** Provide a Spotlight-style quick panel with ⌘K on Mac and navigation search on iPhone. Return local results while typing, including matching titles, institutions, benefits, notes, retained passages and identifiers. Distinguish objects from actions; selecting an action opens the relevant control, never silently changes data. Link matches to the right object, period and evidence.

Offer full results with combinable filters such as institution, card, status, category, date, region, attention and eligibility. Include archived and unfollowed results when requested. Save dynamic queries rather than frozen result lists; allow pinning them on Mac. Local search and filters must work without a model, network or awake Mac on the phone's available data.

Offer a separate, explicit natural-language action. For example, “Which of my unused hotel nights expire before July?” must distinguish known expiries from missing dates and cite the underlying records. Show freshness, scope and missing material. An answer is not a new fact, an external research request or a spending recommendation. Route explicit phone text questions and correction requests to Mac. If unavailable, keep basic search usable and report that analysis is unavailable. Never start AI work on each keystroke.

## Import and manual creation

**G13.** Use one Mac import flow for pasted text, links, images, PDFs and mixed drag-and-drop submissions. Global import defaults to automatic interpretation. A drop on a card, campaign, goal, benefit or institution suggests an editable intent and target. Show what will be added, linked or updated before confirmation. A drop target is evidence of intent, not evidence that the material matches it.

- Permit regrouping, splitting and reassigning materials. One screenshot can contain several cards; several screenshots can overlap. Preview each proposed addition, update, possible duplicate and unresolved match. Follow the [personal catalog rules](Discovery.md#personal-profile-and-eligibility).
- For progress, show the proposed period, goal, value, unit and cutoff. For a grant, distinguish a new instance from additional evidence of an existing one. Flag mismatches rather than silently changing the destination.
- Allow background analysis and later review. Preserve unfinished submissions and partial outcomes across interruption. Retry only failed work, correct the interpretation, create manually, link as evidence, save for reference or explicitly discard. Nothing unrecognized should vanish on dismissal.

**A7 and A8.** On iPhone, a toolbar add action creates a lightweight activity, task, benefit, voucher or allowance with an optional note, link or photo. Save locally without waiting for Mac. Attachments are part of the record. Neither adding one nor syncing it starts or queues AI import. No phone image, webpage or document submission for analysis, even when Mac is available. Explicit text questions and corrections are not a general import channel.

## Device interactions

**G14.** Use direct buttons in Today, swipe and long-press actions in Discovery, inline progress in Tracking and quick credential access and usage in Benefits. A native floating detail bar presents one or two state-specific actions. Put secondary actions in a menu. Distinguish recording signup, claim, delivery and actual use. Require an explicit quantity for multiple uses, confirm consequential or ambiguous changes and prevent permanent deletion by full swipe. Deduplicate repeated taps, provide undo and show pending sync without blocking the local action.

**G15.** Support native keyboard navigation, business actions, multi-selection, Quick Look, side-by-side windows and contextual drops on Mac. Preview batch scope, exclusions and consequences. Report partial failures and allow targeted retry or undo. An optional configurable global quick-import shortcut reads the clipboard only when explicitly invoked. Ordinary background operation must not monitor the clipboard.

Continuous review is an explicit mode: show the current item, supporting material, available decisions and remaining queue. Allow keyboard decisions, deferral, undo and advancement to the next unresolved item. Disable single-key decisions during text entry and outside this mode. Leaving review preserves completed decisions and undecided work. A full shortcut remapping system is not required.

## Background operation and diagnostics

**G11.** The Mac main window and menu bar companion coexist. Optional launch at login starts in the background. Show the Dock icon while a window is open; optionally hide it after the last window closes. Closing a window leaves acquisition and planning running. Explicit Quit stops application processing. Do not promise new analysis during sleep or after quit. On wake or relaunch, reconcile gaps and show last successful coverage. Existing system-scheduled reminders are distinct from new processing.

The menu bar provides upcoming actions, quick import, source and sync health, pause and resume, and shortcuts back to the workspace. An urgent countdown is optional. Settings cover sources, models, interests, notification rules, pairing, backups, retention and developer mode. Keep routine status understandable without diagnostic vocabulary.

**A10.** The Mac operations center shows source availability, last successful read and analysis, current and pending jobs, failures, retry state, sync and backup freshness. Show live, historical and experimental work separately. Prioritize live work. Allow pause, resume, cancellation and scoped retries without silently skipping data. Explain whether a problem is missing input, delayed processing, an unresolved interpretation, failed persistence or a transfer failure. iPhone needs only freshness, sync, offline availability and relevant problems.

Developer mode adds actual model and prompt versions, supplied context, request, raw response, validation decisions, applied rules, outcome reasons, latency and token usage where supplied. Mark unavailable fields rather than inventing them. Allow inspection, isolated reanalysis and deliberate capture of evaluation cases. Diagnostic visibility does not enable indefinite recording. Follow the [retention rules](Records.md#retention-and-deletion) and [review policy](Records.md#correction-and-review).
