# Native experience and operations

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md) · [Interactive reference](../design/index.html)

## Navigation and presentation

**A1 and G1.** Both devices are for actively browsing offers. The only primary destinations, in order, are Discovery, Tracking and Wallet. Pending actions are a temporary summary. Holdings live in Wallet. Search, creation, institutions, operations and settings are not additional primary destinations.

| Context | Mac | iPhone |
|---|---|---|
| First normal entry | Discovery after setup | Discovery |
| Relaunch | Restore the last workspace, valid selection, list position and column widths; fall back to the nearest valid parent | Cold launch into Discovery, not the previous tab |
| Resume | Reopening the window preserves the workspace | Returning from background keeps the current screen and scroll position |
| Explicit destination | A notification or result opens its specific record, period, occurrence or entitlement instead of the default destination. If unavailable, explain rather than opening a different period. | Same |
| Pending actions | Toolbar popover and menu bar access | Toolbar opens an expandable bottom sheet |
| Creation | Separate Import and manual Add controls | Same complete Add menu in every primary space |

**G2 and G3.** Use an adaptive three-column Mac workspace (sidebar, list, detail). Narrow windows can collapse columns without discarding context. Use the three primary destinations followed by collapsible institution groups: banks represented by the person's holdings, all supported payment platforms, and airlines with tracked accounts. Use approved issuer identities, not invented logos. Provide source, analysis and sync health at the sidebar foot; open native Settings separately. Inspect original evidence in detail, not a fourth inspector. On iPhone use three tabs with native navigation stacks, a personal/settings entry and touch-sized contextual actions.

Use native Liquid Glass for navigation, controls, popovers and transient feedback. Keep reading surfaces legible and mostly opaque. Start with useful information, not a decorative hero. Show real card art only when available; otherwise use issuer, product name and optional last four digits. Use tabular numerals for quantities, units, money and dates. Support light/dark, larger text, reduced transparency, increased contrast, keyboard focus and VoiceOver. Provide named alternatives to gestures and shortcuts. State, urgency and selection must not depend on color. Announce the result of a change, not every background event.

## Onboarding

1. On Mac offer a new local library or connection to the existing same-account CloudKit library before scanning. Check availability and originals before resuming. Connecting an existing library is not a reason to restart its history scan. No in-app backup or full-library restore flow.
2. Allow manual use immediately. Explain Messages coverage and request Full Disk Access separately from the local oMLX setup (`Qwen3.5-4B-8bit`). The optional fast remote API is for the one-time initial scan only, with explicit disclosure of the data leaving the device. Do not use it for ongoing work. Let the person choose wx-db groups and subscriptions explicitly; initially select none. Show unavailable upstream integrations as unavailable.
3. **G12.** Start a [resumable scan](Discovery.md#initial-and-ongoing-acquisition) per authorized source when ready. Live work takes priority; distinguish live capture from historical work. Allow cancellation and continuation. Show useful results progressively. Do not call unread history processed or create overdue tasks for closed windows.
4. Offer a dismissible checklist for cards, notifications and optional phone pairing. Skipped card entry is not a confirmed empty catalog. Re-evaluate personal fit from stored facts after changes. Avoid creating a questionnaire or manual interest rules.
5. iPhone setup concerns pairing, local availability and notification permission only. Permission denial does not block browsing, offline changes or the pending summary. No phone AI configuration.

## Pending panel

**G6.** The panel is a projection of upcoming actions, not a home screen, tab, database or notification inbox. Dismiss the transient panel to return to the same place. A deep link resolves to the exact business record. Use the same projection for both panel and badge; never count pending OS notifications.

In this fixed order, omit empty groups and order actionable rows by nearest relevant time within each group:

1. **Needs confirmation (Mac only):** actionable ambiguous receipts; show the supporting passage, candidate periods and a scoped bind or ignore action.
2. **Expiring Wallet items:** verified claim rights, usable vouchers, service pools with known expiry and individual mileage expiry batches within seven days.
3. **Tracked deadlines and openings:** outstanding signup windows and scheduled drops within seven days, including tracked items with reminders off.
4. **Active progress:** honest, dated snapshots for reference. Recording intermediate progress is optional, never a chore.

Count each distinct actionable item in the first three groups once, including Mac confirmations. Deduplicate shared cards, multiple reminder times, and the same occurrence surfaced by both Tracking and Wallet. Reference snapshots and ordinary waits are not counted. No badge at zero. Never pad an empty summary with promotions or diagnostics. Completion clears the applicable item locally, then on peers after sync. Muting, notification denial or opening a link does not complete it. See [reminder policy](Notifications.md).

## Discovery and detail

**G4.** Default to Discovery with Favorites as its only peer scope. Use [automatic relevance](Discovery.md#recognition-and-attention), not a preference editor. Time is primary; institution grouping is secondary. Remember the explicit browsing mode per device. Keep one standard density. Present one row per activity, not per message, card or matching institution.

| Reading order | Required content |
|---|---|
| Identity | Institution and small, accessible saved/tracked marks only when true. Use the group heading for publication date in time mode. |
| Lead | Concrete benefit with essential threshold, maximum, audience or shared cap. Never present a conditional award as unconditional. |
| Context | One decisive restriction or the key Pending/Ineligible reason. Add an imminent outstanding deadline **with its action** when relevant. |

Aim for three lines at standard text size, not a fixed height. Allow wrapping for accessibility and essential qualifiers. A material change may add a dated before/after annotation or name the changed condition when values are unavailable. Do not add a routine Eligible badge or card row.

Keep the original chronological position on corrections, enrichment and reposts. When new matching activities arrive while reading, show a lightweight count at the top; only a tap returns to new content. No forced scroll, push, unread obligation or badge. Do not count reposts, reanalysis or historical backfill as live arrivals.

**G5.** Use a single progressively disclosed detail. Show the campaign name, category, original publication time, benefit, conditions, cadence, action and dates. Explain current eligibility here, including one matching card name and the total match count when applicable, without payment advice. Expose applicable periods, exclusions, limits, evidence and entries without empty filler. A field opens its supporting passage, PDF page or annotated original poster in context. Collapse original official wording by default. Keep community reports, official terms and personal notes separate. Label excerpts, missing originals, lazy downloads, unavailable entry points and unverified claims. On Mac provide explicit read-only AI summary, guarded link metadata, field locks, merge, split and protected single-item or date-range reanalysis with a difference preview. Direct edits are available on either device. Original links survive preview failure.

Save, Track and Not Interested are independent. Saving does not enroll or start tracking. Not Interested hides only this activity from normal Discovery, Favorites and search; keep its saved relationship and provide undo and secondary recovery. No persistent generalization to similar promotions. No effect on existing participation, owned benefits or their reminders.

## Tracking and calendar

**G7.** Tap Track once. Insert immediately with reminders off, no confirmation sheet, and short feedback offering reminder setup and undo. Include all remaining explicitly scheduled occurrences in the current period by default, never extrapolating past the stated term or renewing automatically. Keep the offer in Discovery with a tracked marker. Repeat taps resolve to the same record. When offline without a Mac plan, save the decision immediately and let the user specify a personal reminder independently of official terms. Reconcile later without duplicate reminders.

Keep one row per campaign ordered by time added to Tracking, newest first. Signing up, recording progress, receiving a late reward or changing a deadline does not move it. Support overlapping multi-select states (pending enrollment, in progress, awaiting claim, awaiting delivery, history); match any selected state, then deduplicate. Show the current action and write out the unresolved prior period, reward and state in the same row. Preserve independent tiers. Normal waiting belongs here, not in the pending badge.

For a tracked open manual signup window, allow confirming enrollment in offer detail after verifying the exact period or occurrence. No manual signup task for organizer enrollment or no-enrollment offers. Opening a link cannot mark enrollment. Record progress inline with period, goal, unit, value and cutoff date. Distinguish a known total, increment, remaining gap and confirmed achievement. Skip one occurrence, skip a period and stop future tracking are different scopes. Preserve completed and outstanding outcomes. See [participation examples](Participation.md#required-examples).

The alternate calendar shows real enrollment windows, drops, earning boundaries, claim cutoffs and expected settlements. Use a full month on Mac, compact month and day agenda on iPhone. Label estimated dates as informational; they are not deadlines or reminders. From an event, open the matching period, occurrence and tier.

## Wallet and profiles

**G8.** Start in By Card / Account. Offer By Expiry and remember the last view independently per device. Cards, accounts and memberships are editable here. Keep cards without benefits in their normal position as compact rows in the unfiltered card view. A manually held benefit can exist without a card. Editing a profile from an entitlement returns to the same view, filters and position. One Add entry accepts both profile and entitlement types. No separate Holdings destination or Wallet favorites.

Show current, usable, claimable, awaiting delivery, used and expired states as appropriate. A projection of a personal pending award is not a usable balance. In By Expiry, sort by the next real deadline and name what expires. Do not turn missing dates into lifetime validity. Show entitlement owner, restrictions, last confirmation and evidence. Use a state-specific action, not a generic redemption button.

- **Instances:** distinguish credentials, not just face values. Let the user copy or display a usable code, mark the exact instance used, mute it independently and undo. Identify dynamic codes and live retrieval requirements.
- **Pools:** show the same balance and sharing count under every linked card. Count once. Display the latest change with full ledger on demand. Select quantity explicitly, including fractional use. Calibration replaces the current balance, not an extra debit.
- **Mileage:** show spendable balance, status, qualifying miles and segments, specific expiry batches and last successful refresh. Mark reauthentication separately from zero. Mac handles official refresh and re-login. Phone supports cached reading and manual calibration.
- **Claim rights, memberships and standing privileges:** distinguish claim, actual delivery, activation, validity and conditional access. Do not imply an issued voucher or assign a fabricated visit count.

Maintain card/account type, issuer, network, tier, primary/supplementary status, region, membership links and optional details; let the person explicitly finish initial entry. Preview effects before consolidating, replacing, closing or downgrading a card. Independent credentials, pending payouts, surviving shared access and historical records must not disappear. See [profile requirements](Discovery.md#personal-profile-and-eligibility).

**G9.** An institution shortcut opens that institution's offers first, with in-page switches to Tracking and Cards & Benefits. This is not Discovery's institution grouping. Use the same objects; do not duplicate history, balances or personal decisions. No institution pins. On phone expose the institution from the relevant record or list.

## Search and questions

**A6 and G10.** One search field begins in the current scope. From Favorites, show the additional visible Discovery match count after the same filters and support one-step expansion. Explicit Global search carries the query across spaces, grouping activity, participation and Wallet results including profiles. Label unmatched genuine offers as unassociated. Do not disclose hidden activities via ordinary counts or matches; their independent records stay accessible. Restore local filters and position on return. Mac Command-K opens global search directly.

Use on-device `.searchable(tokens:)` and in-memory search with short Chinese terms, script normalization, Pinyin, aliases and synonyms. Temporary filters cover institution, card, status, category, date, region and eligibility as applicable. Combine alternatives within a dimension and intersect different dimensions. Preserve applicable conditions when switching organization or expanding scope, not across independent queries. Do not impose activity-specific filters on unrelated records. No saved query manager, network, model call, system indexing or AI Q&A.

## Import and manual creation

**G13.** Keep a single Mac import sheet separate from Add. Accept pasted text/links, images including bank screenshots, and PDFs. Infer an editable target, preview additions, duplicates, protected fields and updates before commit. Allow confirmation, correction, retry or explicit discard. Do not monitor the clipboard.

**A7/A8.** On iPhone the same Add menu, in order, offers Offer, Tracking, Benefit, Card, Account/Membership in every space. Contextual creation inside a card may prefill ownership. Allow offline notes, links, credential fields and camera/library attachments. Save locally without waiting. Sync attachments as personal records, never as requests for Mac AI extraction. Cache clearing must not delete pending uploads or originals.

## Device interactions

**G14.** On iPhone a swipe reveals Save or Track buttons; a long press exposes Not Interested. Keep alternatives in detail. Float one or two contextual actions. Prevent full-swipe permanent deletion, double consumption and duplicate tracking. Separate recording a real signup, claim, delivery or use from navigating to an external service. Give delete, use, hide and skip a short undo. Undo corrects a local record, not an external action.

**G15.** Support keyboard navigation, focus restoration, the app search shortcut and confirmation of consequential changes. One-tap tracking needs no preflight confirmation. No continuous single-key review or global clipboard shortcut.

## Background operation and diagnostics

**G11.** The Mac main window and menu bar companion coexist. Optional login launch starts in the background. Closing the window leaves acquisition and planning running; explicit Quit stops processing. Sleep and quit do not promise new analysis. On wake or relaunch reconcile gaps and show last successful coverage. The menu bar exposes pending actions, quick import, health, pause/resume and reopening. Previously scheduled local notifications are distinct from new processing.

**A10.** Mac Settings covers sources, local model readiness, optional initial acceleration, reminders, sync, attachment/retention information and 30-day trash. The operations center shows last successful capture and analysis, live work versus backfill, failures, scoped retry, pause/resume/cancel and necessary logs. Keep raw per-inference debugging and evaluation tools outside the production app. Support explicit single-item and date-range reanalysis. The iPhone personal entry provides sync freshness, pending uploads, local cache controls, reminder device and quiet hours. Display collapsible, actionable explanations only where affected. Distinguish missing permission, unavailable model, unavailable network, unavailable CloudKit and stale airline sessions. Never turn service errors into pending business actions.
